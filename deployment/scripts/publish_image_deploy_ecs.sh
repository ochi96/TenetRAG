#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BOOTSTRAP_DIR="${BOOTSTRAP_DIR:-${REPO_ROOT}/infra/terraform/bootstrap}"
INGESTION_DIR="${INGESTION_DIR:-${REPO_ROOT}/infra/terraform/ingestion}"
DOCKERFILE_PATH="${DOCKERFILE_PATH:-${REPO_ROOT}/deployment/docker/Dockerfile.worker}"
AWS_REGION="${AWS_REGION:-us-east-1}"
PLATFORM="${PLATFORM:-linux/amd64}"
SKIP_ECS_UPDATE="${SKIP_ECS_UPDATE:-0}"

if git -C "${REPO_ROOT}" rev-parse --short HEAD >/dev/null 2>&1; then
  DEFAULT_TAG="sha-$(git -C "${REPO_ROOT}" rev-parse --short HEAD)"
else
  DEFAULT_TAG="$(date +%Y%m%d%H%M%S)"
fi

TAG="${1:-${DEFAULT_TAG}}"

if [[ -z "${ECR_REPO_URL:-}" ]]; then
  ECR_REPO_URL="$(
    terraform -chdir="${BOOTSTRAP_DIR}" output -json ecr_repository_urls \
      | python3 -c 'import sys, json; print(json.load(sys.stdin)["worker"])'
  )"
fi

REGISTRY="${ECR_REPO_URL%%/*}"
PINNED_IMAGE="${ECR_REPO_URL}:${TAG}"
LATEST_IMAGE="${ECR_REPO_URL}:latest"

echo "Logging into ECR registry ${REGISTRY} (${AWS_REGION})..."
aws ecr get-login-password --region "${AWS_REGION}" \
  | docker login --username AWS --password-stdin "${REGISTRY}"

echo "Building and pushing ${PINNED_IMAGE} and ${LATEST_IMAGE} (${PLATFORM})..."
docker buildx build \
  --platform "${PLATFORM}" \
  -f "${DOCKERFILE_PATH}" \
  -t "${PINNED_IMAGE}" \
  -t "${LATEST_IMAGE}" \
  --push \
  "${REPO_ROOT}"

if [[ "${SKIP_ECS_UPDATE}" == "1" ]]; then
  echo "SKIP_ECS_UPDATE=1 set; skipping ECS task definition and service update."
  exit 0
fi

echo "Reading ECS outputs from ${INGESTION_DIR}..."
ECS_META_JSON="$(terraform -chdir="${INGESTION_DIR}" output -json)"

read -r CLUSTER_NAME SERVICE_NAME TASK_FAMILY < <(
  python3 -c '
import json, sys

outputs = json.load(sys.stdin)
def val(k):
    item = outputs.get(k)
    if not item or "value" not in item or not item["value"]:
        raise SystemExit(f"Missing required ingestion Terraform output: {k}")
    return str(item["value"])

print(val("ecs_cluster_name"), val("ecs_service_name"), val("worker_task_family"))
' <<<"${ECS_META_JSON}"
)

echo "Fetching current task definition for family '${TASK_FAMILY}'..."
RAW_TD_JSON="$(
  aws ecs describe-task-definition \
    --region "${AWS_REGION}" \
    --task-definition "${TASK_FAMILY}" \
    --query 'taskDefinition' \
    --output json
)"

NEW_TD_JSON="$(
  python3 -c '
import json, sys

image_uri = sys.argv[1]
td = json.load(sys.stdin)

for field in (
    "taskDefinitionArn",
    "revision",
    "status",
    "requiresAttributes",
    "compatibilities",
    "registeredAt",
    "registeredBy",
):
    td.pop(field, None)

containers = td.get("containerDefinitions") or []
if not containers:
    raise SystemExit("Task definition has no containerDefinitions")

containers[0]["image"] = image_uri
print(json.dumps(td))
' "${PINNED_IMAGE}" <<<"${RAW_TD_JSON}"
)"

NEW_REVISION_ARN="$(
  aws ecs register-task-definition \
    --region "${AWS_REGION}" \
    --cli-input-json "${NEW_TD_JSON}" \
    --query 'taskDefinition.taskDefinitionArn' \
    --output text
)"

echo "Registered new task definition revision: ${NEW_REVISION_ARN}"
echo "Updating ECS service '${SERVICE_NAME}' in cluster '${CLUSTER_NAME}'..."

aws ecs update-service \
  --region "${AWS_REGION}" \
  --cluster "${CLUSTER_NAME}" \
  --service "${SERVICE_NAME}" \
  --task-definition "${NEW_REVISION_ARN}" \
  --output text >/dev/null

echo "Done. Service '${SERVICE_NAME}' now points to ${NEW_REVISION_ARN} (${PINNED_IMAGE})."