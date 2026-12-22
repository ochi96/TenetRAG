#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DOCKERFILE_PATH="${DOCKERFILE_PATH:-${REPO_ROOT}/deployment/docker/Dockerfile.worker}"
AWS_REGION="${AWS_REGION:-us-east-1}"
SSM_PREFIX="${SSM_PREFIX:-/tenetrag/dev}"
ECR_REPO_KEY="${ECR_REPO_KEY:-worker}"
PLATFORM="${PLATFORM:-linux/amd64}"
SKIP_ECS_UPDATE="${SKIP_ECS_UPDATE:-0}"
FORCE_NEW_DEPLOYMENT="${FORCE_NEW_DEPLOYMENT:-1}"

# Normalize prefix (no trailing slash)
SSM_PREFIX="${SSM_PREFIX%/}"

ssm_get() {
  local name="$1"
  aws ssm get-parameter \
    --region "${AWS_REGION}" \
    --name "${name}" \
    --query 'Parameter.Value' \
    --output text
}

if git -C "${REPO_ROOT}" rev-parse --short HEAD >/dev/null 2>&1; then
  DEFAULT_TAG="sha-$(git -C "${REPO_ROOT}" rev-parse --short HEAD)"
else
  DEFAULT_TAG="$(date +%Y%m%d%H%M%S)"
fi

TAG="${1:-${DEFAULT_TAG}}"

if [[ -z "${ECR_REPO_URL:-}" ]]; then
  echo "Resolving ECR repository '${ECR_REPO_KEY}' from SSM ${SSM_PREFIX}/bootstrap/ecr/repositories_json..."
  REPOS_JSON="$(ssm_get "${SSM_PREFIX}/bootstrap/ecr/repositories_json")"
  ECR_REPO_URL="$(
    python3 -c '
import json, sys

key = sys.argv[1]
repos = json.load(sys.stdin)
url = repos.get(key)
if not url:
    raise SystemExit(f"ECR repo key {key!r} not found in repositories_json: {list(repos.keys())}")
print(url.strip())
' "${ECR_REPO_KEY}" <<<"${REPOS_JSON}"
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

echo "Reading ECS metadata from SSM under ${SSM_PREFIX}/ingestion/..."
CLUSTER_NAME="$(ssm_get "${SSM_PREFIX}/ingestion/ecs_cluster_name")"
SERVICE_NAME="$(ssm_get "${SSM_PREFIX}/ingestion/ecs_service_name")"
TASK_FAMILY="$(ssm_get "${SSM_PREFIX}/ingestion/task_family")"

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

UPDATE_ARGS=(
  --region "${AWS_REGION}"
  --cluster "${CLUSTER_NAME}"
  --service "${SERVICE_NAME}"
  --task-definition "${NEW_REVISION_ARN}"
)

if [[ "${FORCE_NEW_DEPLOYMENT}" == "1" ]]; then
  UPDATE_ARGS+=(--force-new-deployment)
fi

aws ecs update-service "${UPDATE_ARGS[@]}" --output text >/dev/null

echo "Done. Service '${SERVICE_NAME}' now points to ${NEW_REVISION_ARN} (${PINNED_IMAGE})."