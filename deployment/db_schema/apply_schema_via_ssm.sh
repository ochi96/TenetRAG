#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NETWORKING_DIR="${NETWORKING_DIR:-${REPO_ROOT}/infra/terraform/networking}"
DATABASE_DIR="${DATABASE_DIR:-${REPO_ROOT}/infra/terraform/database}"
AWS_REGION="${AWS_REGION:-us-east-1}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.micro}"
LOCAL_PORT="${LOCAL_PORT:-15432}"
TEMP_TAG_NAME="tenetrag-schema-jumphost"

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

require_cmd aws
require_cmd python3
require_cmd terraform

NET_JSON="$(terraform -chdir="${NETWORKING_DIR}" output -json)"
DB_JSON="$(terraform -chdir="${DATABASE_DIR}" output -json)"

read -r SUBNET_ID SG_ID DB_HOST < <(
  python3 -c '
import json, sys

net = json.loads(sys.argv[1])
db = json.loads(sys.argv[2])

def net_val(k):
    v = net.get(k, {}).get("value")
    if not v:
        raise SystemExit(f"Missing networking output: {k}")
    return v

def db_val(k):
    return db.get(k, {}).get("value")

subnets = net_val("private_subnet_ids")
if not isinstance(subnets, list) or not subnets:
    raise SystemExit("private_subnet_ids must be a non-empty list")

sg = net_val("workload_security_group_id")
host = db_val("db_proxy_endpoint") or db_val("db_cluster_endpoint")
if not host:
    raise SystemExit("Missing db_proxy_endpoint and db_cluster_endpoint in database outputs")

print(subnets[0], sg, host)
' "${NET_JSON}" "${DB_JSON}"
)

AMI_ID="$(
  aws ssm get-parameter \
    --region "${AWS_REGION}" \
    --name "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64" \
    --query "Parameter.Value" \
    --output text
)"

ROLE_NAME="tenetrag-ssm-jumphost-role-$$"
PROFILE_NAME="tenetrag-ssm-jumphost-profile-$$"
INSTANCE_ID=""
SSM_PID=""

cleanup() {
  set +e
  if [[ -n "${SSM_PID}" ]]; then
    kill "${SSM_PID}" >/dev/null 2>&1 || true
    wait "${SSM_PID}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${INSTANCE_ID}" ]]; then
    echo "Terminating temporary EC2 instance ${INSTANCE_ID}..."
    aws ec2 terminate-instances --region "${AWS_REGION}" --instance-ids "${INSTANCE_ID}" >/dev/null 2>&1 || true
    aws ec2 wait instance-terminated --region "${AWS_REGION}" --instance-ids "${INSTANCE_ID}" >/dev/null 2>&1 || true
  fi
  aws iam remove-role-from-instance-profile --instance-profile-name "${PROFILE_NAME}" --role-name "${ROLE_NAME}" >/dev/null 2>&1 || true
  aws iam delete-instance-profile --instance-profile-name "${PROFILE_NAME}" >/dev/null 2>&1 || true
  aws iam detach-role-policy --role-name "${ROLE_NAME}" --policy-arn "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" >/dev/null 2>&1 || true
  aws iam delete-role --role-name "${ROLE_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Creating temporary IAM role and instance profile for SSM..."
aws iam create-role \
  --role-name "${ROLE_NAME}" \
  --assume-role-policy-document '{
    "Version": "2012-10-17",
    "Statement": [{
      "Effect": "Allow",
      "Principal": {"Service": "ec2.amazonaws.com"},
      "Action": "sts:AssumeRole"
    }]
  }' >/dev/null

aws iam attach-role-policy \
  --role-name "${ROLE_NAME}" \
  --policy-arn "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"

aws iam create-instance-profile --instance-profile-name "${PROFILE_NAME}" >/dev/null
aws iam add-role-to-instance-profile --instance-profile-name "${PROFILE_NAME}" --role-name "${ROLE_NAME}"

# Wait until the instance profile is readable by IAM/EC2 before launching
aws iam wait instance-profile-exists --instance-profile-name "${PROFILE_NAME}"
sleep 5

echo "Launching temporary ${INSTANCE_TYPE} instance in subnet ${SUBNET_ID}..."
INSTANCE_ID="$(
  aws ec2 run-instances \
    --region "${AWS_REGION}" \
    --image-id "${AMI_ID}" \
    --instance-type "${INSTANCE_TYPE}" \
    --subnet-id "${SUBNET_ID}" \
    --security-group-ids "${SG_ID}" \
    --iam-instance-profile "Name=${PROFILE_NAME}" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${TEMP_TAG_NAME}},{Key=Ephemeral,Value=true}]" \
    --query "Instances[0].InstanceId" \
    --output text
)"

echo "Waiting for EC2 instance ${INSTANCE_ID} to reach running and healthy status checks..."
aws ec2 wait instance-running --region "${AWS_REGION}" --instance-ids "${INSTANCE_ID}"
aws ec2 wait instance-status-ok --region "${AWS_REGION}" --instance-ids "${INSTANCE_ID}"

echo "Waiting for SSM agent on ${INSTANCE_ID} to report PingStatus=Online..."
SSM_READY=0
for _ in $(seq 1 40); do
  PING_STATUS="$(
    aws ssm describe-instance-information \
      --region "${AWS_REGION}" \
      --filters "Key=InstanceIds,Values=${INSTANCE_ID}" \
      --query "InstanceInformationList[0].PingStatus" \
      --output text 2>/dev/null || true
  )"
  if [[ "${PING_STATUS}" == "Online" ]]; then
    SSM_READY=1
    break
  fi
  sleep 5
done

if [[ "${SSM_READY}" -ne 1 ]]; then
  echo "Timed out waiting for SSM PingStatus=Online on ${INSTANCE_ID} (last status: ${PING_STATUS:-unknown})." >&2
  exit 1
fi

echo "Starting SSM port forward 127.0.0.1:${LOCAL_PORT} -> ${DB_HOST}:5432..."
aws ssm start-session \
  --region "${AWS_REGION}" \
  --target "${INSTANCE_ID}" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "{\"host\":[\"${DB_HOST}\"],\"portNumber\":[\"5432\"],\"localPortNumber\":[\"${LOCAL_PORT}\"]}" \
  >/tmp/tenetrag-ssm-tunnel-$$.log 2>&1 &
SSM_PID=$!

echo "Waiting for local tunnel port 127.0.0.1:${LOCAL_PORT} to accept connections..."
TUNNEL_READY=0
for _ in $(seq 1 30); do
  if ! kill -0 "${SSM_PID}" >/dev/null 2>&1; then
    echo "SSM port-forwarding process exited early. Tunnel log:" >&2
    cat "/tmp/tenetrag-ssm-tunnel-$$.log" >&2 || true
    exit 1
  fi
  if python3 -c '
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.settimeout(1.0)
try:
    s.connect(("127.0.0.1", int(sys.argv[1])))
    s.close()
    sys.exit(0)
except OSError:
    sys.exit(1)
' "${LOCAL_PORT}"; then
    TUNNEL_READY=1
    break
  fi
  sleep 1
done

rm -f "/tmp/tenetrag-ssm-tunnel-$$.log"

if [[ "${TUNNEL_READY}" -ne 1 ]]; then
  echo "Timed out waiting for local port 127.0.0.1:${LOCAL_PORT} to listen." >&2
  exit 1
fi

echo "Applying schema through tunnel on 127.0.0.1:${LOCAL_PORT}..."
DB_HOST="127.0.0.1" DB_PORT="${LOCAL_PORT}" AWS_REGION="${AWS_REGION}" \
  python3 "${REPO_ROOT}/deployment/db_schema/apply_schema.py"

echo "Schema applied cleanly. Cleaning up temporary EC2 instance..."