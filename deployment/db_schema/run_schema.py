import os
import subprocess
import time
from pathlib import Path
import boto3
from botocore.exceptions import ClientError

REGION = os.getenv("AWS_REGION", "us-east-1")
SSM_PREFIX = os.getenv("SSM_PREFIX", "/tenetrag/dev").rstrip("/")
INSTANCE_ID_PARAM = f"{SSM_PREFIX}/utility/instance_id"
SCHEMA_BUCKET_PARAM = f"{SSM_PREFIX}/bootstrap/buckets/db_schema_name"

LOCAL_SCHEMA_DIR = Path(os.getenv("LOCAL_SCHEMA_DIR", "schema")).resolve()
REMOTE_SCHEMA_DIR = os.getenv("REMOTE_SCHEMA_DIR", "/home/ec2-user/schema")
SCHEMA_APPLY_CMD = os.getenv("SCHEMA_APPLY_CMD", "python3 apply_schema.py")
SYNC_DELETE = os.getenv("SYNC_DELETE", "1") == "1"

ssm = boto3.client("ssm", region_name=REGION)
ec2 = boto3.client("ec2", region_name=REGION)


def get_ssm_param(name: str) -> str | None:
    try:
        resp = ssm.get_parameter(Name=name)
        return resp["Parameter"]["Value"]
    except ClientError as e:
        if e.response["Error"]["Code"] == "ParameterNotFound":
            return None
        raise


def sync_schema_to_s3(bucket: str) -> None:
    if not LOCAL_SCHEMA_DIR.is_dir():
        raise FileNotFoundError(f"Local schema directory not found: {LOCAL_SCHEMA_DIR}")

    cmd = [
        "aws",
        "s3",
        "sync",
        f"{LOCAL_SCHEMA_DIR}/",
        f"s3://{bucket}/",
        "--region",
        REGION,
    ]
    if SYNC_DELETE:
        cmd.append("--delete")

    subprocess.run(cmd, check=True)


def is_instance_running(instance_id: str) -> bool:
    resp = ec2.describe_instances(InstanceIds=[instance_id])
    reservations = resp.get("Reservations", [])
    if not reservations or not reservations[0].get("Instances"):
        return False
    return reservations[0]["Instances"][0]["State"]["Name"] == "running"


def wait_for_ssm_online(instance_id: str, timeout_s: int = 240) -> None:
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        info = ssm.describe_instance_information(
            Filters=[{"Key": "InstanceIds", "Values": [instance_id]}]
        ).get("InstanceInformationList", [])
        if info and info[0].get("PingStatus") == "Online":
            return
        time.sleep(5)
    raise TimeoutError(f"SSM agent did not come Online for {instance_id}")


def run_remote_schema(instance_id: str, bucket: str) -> None:
    commands = [
        "set -euo pipefail",
        f"export AWS_REGION={REGION} SSM_PREFIX={SSM_PREFIX}",
        f"mkdir -p {REMOTE_SCHEMA_DIR}",
        f"aws s3 sync s3://{bucket}/ {REMOTE_SCHEMA_DIR}/ --delete --region {REGION}",
        "python3 -m pip install --quiet boto3 'psycopg[binary]' || true",
        # dnf install -y -q docker || yum install -y -q docker || true
        # systemctl enable --now docker || true
        f"cd {REMOTE_SCHEMA_DIR} && {SCHEMA_APPLY_CMD}",
    ]
    cmd = ssm.send_command(
        InstanceIds=[instance_id],
        DocumentName="AWS-RunShellScript",
        Parameters={"commands": commands},
    )
    cmd_id = cmd["Command"]["CommandId"]

    while True:
        inv = ssm.get_command_invocation(CommandId=cmd_id, InstanceId=instance_id)
        status = inv["Status"]
        if status == "Success":
            print(inv.get("StandardOutputContent", ""))
            return
        if status in {"Failed", "Cancelled", "TimedOut", "Cancelling"}:
            raise RuntimeError(
                f"SSM command failed ({status}):\n"
                f"STDOUT:\n{inv.get('StandardOutputContent', '')}\n"
                f"STDERR:\n{inv.get('StandardErrorContent', '')}"
            )
        time.sleep(3)


def main() -> None:
    schema_bucket = get_ssm_param(SCHEMA_BUCKET_PARAM)
    if not schema_bucket:
        raise RuntimeError(f"Missing SSM parameter: {SCHEMA_BUCKET_PARAM}")

    sync_schema_to_s3(schema_bucket)

    instance_id = get_ssm_param(INSTANCE_ID_PARAM)
    print(instance_id)
    # if not instance_id or not is_instance_running(instance_id):
    #     raise RuntimeError(
    #         f"Utility instance missing/not running ({INSTANCE_ID_PARAM}={instance_id}). "
    #         "Provision the utility layer first."
    #     )

    wait_for_ssm_online(instance_id)
    run_remote_schema(instance_id, schema_bucket)


if __name__ == "__main__":
    main()