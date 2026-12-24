#!/usr/bin/env python3
"""Read remote_db_restore.sh locally and run it on the utility EC2 via SSM (base64)."""

from __future__ import annotations

import argparse
import base64
import os
import sys
import time
from pathlib import Path

import boto3

SCRIPT_PATH = Path(__file__).with_name("remote_db_restore.sh")
FAILED_STATES = {"Failed", "Cancelled", "TimedOut", "Cancelling"}


def main() -> int:
    parser = argparse.ArgumentParser(description="Restore TenetRAG DB from S3 via utility EC2.")
    parser.add_argument("--region", default=os.getenv("AWS_REGION", "us-east-1"))
    parser.add_argument("--env", default=os.getenv("ENVIRONMENT", "dev"))
    parser.add_argument("--db-name", default=os.getenv("DB_NAME", "tenetrag"))
    parser.add_argument("--prefix", default="db-backups")
    parser.add_argument("--backup-id", default="", help="Specific backup ID; defaults to latest.json.")
    parser.add_argument("--pg-major", default="18", help="Expected pg_restore major version.")
    parser.add_argument(
        "--force",
        action="store_true",
        help="Allow restoring over an existing non-empty public schema.",
    )
    parser.add_argument("--ssm-timeout", type=int, default=900)
    args = parser.parse_args()

    if not SCRIPT_PATH.is_file():
        raise FileNotFoundError(f"Missing remote restore script: {SCRIPT_PATH}")

    prefix = f"/tenetrag/{args.env}"
    ssm = boto3.client("ssm", region_name=args.region)
    ec2 = boto3.client("ec2", region_name=args.region)

    instance_id = ssm.get_parameter(Name=f"{prefix}/utility/instance_id")["Parameter"]["Value"]
    bucket = ssm.get_parameter(Name=f"{prefix}/bootstrap/artifacts/bucket_name")["Parameter"]["Value"]

    reservations = ec2.describe_instances(InstanceIds=[instance_id]).get("Reservations", [])
    instances = reservations[0].get("Instances", []) if reservations else []
    state = instances[0]["State"]["Name"] if instances else "missing"
    if state != "running":
        raise RuntimeError(f"Utility EC2 {instance_id} is {state}, not running.")

    deadline = time.monotonic() + args.ssm_timeout
    while True:
        info = ssm.describe_instance_information(
            Filters=[{"Key": "InstanceIds", "Values": [instance_id]}]
        ).get("InstanceInformationList", [])
        if info and info[0].get("PingStatus") == "Online":
            break
        if time.monotonic() >= deadline:
            raise TimeoutError(f"SSM agent did not come Online for {instance_id}.")
        time.sleep(5)

    raw_bytes = SCRIPT_PATH.read_text(encoding="utf-8").replace("\r\n", "\n").encode("utf-8")
    b64_script = base64.b64encode(raw_bytes).decode("ascii")
    allow_dirty = "1" if args.force else "0"

    commands = [
        "set -euo pipefail",
        (
            f"export AWS_REGION={args.region} SSM_PREFIX={prefix} "
            f"ARTIFACTS_BUCKET={bucket} DB_NAME={args.db_name} "
            f"BACKUP_PREFIX={args.prefix.strip('/')} BACKUP_ID='{args.backup_id}' "
            f"EXPECTED_PG_MAJOR={args.pg_major} ALLOW_DIRTY_RESTORE={allow_dirty}"
        ),
        f"printf '%s' '{b64_script}' | base64 -d > /tmp/remote_db_restore.sh",
        "chmod +x /tmp/remote_db_restore.sh",
        "/tmp/remote_db_restore.sh",
    ]

    cmd_id = ssm.send_command(
        InstanceIds=[instance_id],
        DocumentName="AWS-RunShellScript",
        Parameters={"commands": commands},
    )["Command"]["CommandId"]

    while True:
        inv = ssm.get_command_invocation(CommandId=cmd_id, InstanceId=instance_id)
        status = inv["Status"]
        if status == "Success":
            print(inv.get("StandardOutputContent", "").strip())
            return 0
        if status in FAILED_STATES:
            raise RuntimeError(
                f"SSM restore failed ({status}):\n"
                f"STDOUT:\n{inv.get('StandardOutputContent', '')}\n"
                f"STDERR:\n{inv.get('StandardErrorContent', '')}"
            )
        time.sleep(3)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1)