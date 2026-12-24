#!/usr/bin/env bash
set -euo pipefail

ECR_URL="812313738995.dkr.ecr.us-east-1.amazonaws.com/tenetrag-dev-rag"
TAG="latest"
REGION="us-east-1"
REGISTRY="${ECR_URL%%/*}"

aws ecr get-login-password --region "$REGION" \
  | docker login --username AWS --password-stdin "$REGISTRY"


docker buildx build \
  --platform linux/amd64 \
  -f deployment/docker/Dockerfile.api \
  -t "${ECR_URL}:${TAG}" \
  -t "${ECR_URL}:latest" \
  --push \
  .