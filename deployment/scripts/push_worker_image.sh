#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../" && pwd)"
BOOTSTRAP_DIR="${BOOTSTRAP_DIR:-${REPO_ROOT}/infra/terraform/bootstrap}"
DOCKERFILE_PATH="${DOCKERFILE_PATH:-${REPO_ROOT}/deployment/docker/Dockerfile.worker}"
AWS_REGION="${AWS_REGION:-us-east-1}"
PLATFORM="${PLATFORM:-linux/amd64}"

if [[ -z "${ECR_REPO_URL:-}" ]]; then
  ECR_REPO_URL="$(
  terraform -chdir="${BOOTSTRAP_DIR}" output -json ecr_repository_urls \
    | python3 -c 'import sys, json; data = json.load(sys.stdin); print(data["worker"])'
)"
fi

if [[ -z "${ECR_REPO_URL:-}" ]]; then
  echo "Error: ECR_REPO_URL is not set and could not be read from bootstrap Terraform output 'ecr_repository_urls.worker'." >&2
  exit 1
fi

REGISTRY_HOST="${ECR_REPO_URL%%/*}"

if git -C "${REPO_ROOT}" rev-parse --short HEAD >/dev/null 2>&1; then
  GIT_SHA="$(git -C "${REPO_ROOT}" rev-parse --short HEAD)"
  IMAGE_TAG="${IMAGE_TAG:-sha-${GIT_SHA}}"
else
  IMAGE_TAG="${IMAGE_TAG:-$(date +%Y%m%d%H%M%S)}"
fi

echo "Authenticating Docker to ECR registry ${REGISTRY_HOST} (${AWS_REGION})..."
aws ecr get-login-password --region "${AWS_REGION}" \
  | docker login --username AWS --password-stdin "${REGISTRY_HOST}"

echo "Building and pushing ${ECR_REPO_URL}:${IMAGE_TAG} and ${ECR_REPO_URL}:latest (${PLATFORM})..."
echo "Repo root ${REPO_ROOT}, Bootstrap dir: ${BOOTSTRAP_DIR}"
docker buildx build \
  --platform "${PLATFORM}" \
  -f "${DOCKERFILE_PATH}" \
  -t "${ECR_REPO_URL}:${IMAGE_TAG}" \
  -t "${ECR_REPO_URL}:latest" \
  --push \
  "${REPO_ROOT}"

echo "Successfully pushed:"
echo "  - ${ECR_REPO_URL}:${IMAGE_TAG}"
echo "  - ${ECR_REPO_URL}:latest"