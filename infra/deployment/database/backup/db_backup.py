#!/usr/bin/env python3
"""Read remote_db_backup.sh locally and run it on the utility EC2 via SSM."""

from __future__ import annotations

import argparse
import os
import sys
import time
from pathlib import Path
import base64
import boto3

SCRIPT_PATH = Path(__file__).with_name("remote_db_backup.sh")
FAILED_STATES = {"Failed", "Cancelled", "TimedOut", "Cancelling"}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--region", default=os.getenv("AWS_REGION", "us-east-1"))
    parser.add_argument("--env", default=os.getenv("ENVIRONMENT", "dev"))
    parser.add_argument("--db-name", default=os.getenv("DB_NAME", "tenetrag"))
    parser.add_argument("--prefix", default="db-backups")
    args = parser.parse_args()

    prefix = f"/tenetrag/{args.env}"
    ssm = boto3.client("ssm", region_name=args.region)
    ec2 = boto3.client("ec2", region_name=args.region)

    instance_id = ssm.get_parameter(Name=f"{prefix}/utility/instance_id")["Parameter"]["Value"]
    bucket = ssm.get_parameter(Name=f"{prefix}/bootstrap/artifacts/bucket_name")["Parameter"]["Value"]

    state = ec2.describe_instances(InstanceIds=[instance_id])["Reservations"][0]["Instances"][0]["State"]["Name"]
    if state != "running":
        raise RuntimeError(f"Utility EC2 {instance_id} is {state}, not running.")

    while True:
        info = ssm.describe_instance_information(
            Filters=[{"Key": "InstanceIds", "Values": [instance_id]}]
        ).get("InstanceInformationList", [])
        if info and info[0].get("PingStatus") == "Online":
            break
        time.sleep(5)


    raw_bytes = SCRIPT_PATH.read_text(encoding="utf-8").replace("\r\n", "\n").encode("utf-8")
    b64_script = base64.b64encode(raw_bytes).decode("ascii")

    commands = [
        "set -euo pipefail",
        f"export AWS_REGION={args.region} SSM_PREFIX={prefix} ARTIFACTS_BUCKET={bucket} DB_NAME={args.db_name} BACKUP_PREFIX={args.prefix}",
        f"printf '%s' '{b64_script}' | base64 -d > /tmp/remote_db_backup.sh",
        "chmod +x /tmp/remote_db_backup.sh",
        "wc -l /tmp/remote_db_backup.sh && head -n 30 /tmp/remote_db_backup.sh",
        "/tmp/remote_db_backup.sh",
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
            raise RuntimeError(inv.get("StandardErrorContent") or inv.get("StandardOutputContent") or status)
        time.sleep(3)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1)