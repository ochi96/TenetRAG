#!/usr/bin/env bash
set -euo pipefail

: "${AWS_REGION:?}"
: "${SSM_PREFIX:?}"
: "${ARTIFACTS_BUCKET:?}"

DB_NAME="${DB_NAME:-tenetrag}"
DB_SSLMODE="${DB_SSLMODE:-require}"
PREFIX="${BACKUP_PREFIX:-db-backups}"

DB_HOST=$(aws ssm get-parameter --region "$AWS_REGION" --name "${SSM_PREFIX}/db/host" --query Parameter.Value --output text)
DB_PORT=$(aws ssm get-parameter --region "$AWS_REGION" --name "${SSM_PREFIX}/db/port" --query Parameter.Value --output text)
SECRET_ARN=$(aws ssm get-parameter --region "$AWS_REGION" --name "${SSM_PREFIX}/db/secret_arn" --query Parameter.Value --output text)
SECRET_JSON=$(aws secretsmanager get-secret-value --region "$AWS_REGION" --secret-id "$SECRET_ARN" --query SecretString --output text)

PGUSER=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["username"])' <<< "$SECRET_JSON")
PGPASSWORD=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["password"])' <<< "$SECRET_JSON")
export PGPASSWORD PGSSLMODE="$DB_SSLMODE"

WORKDIR=$(mktemp -d /tmp/tenetrag-backup-XXXXXX)
trap 'rm -rf "$WORKDIR"' EXIT

BACKUP_ID=$(date -u +"%Y%m%dT%H%M%SZ")
BASE="${PREFIX%/}/${BACKUP_ID}"
DUMP_FILE="$WORKDIR/tenetrag.dump"
MANIFEST_FILE="$WORKDIR/manifest.json"
LATEST_FILE="$WORKDIR/latest.json"

pg_dump -h "$DB_HOST" -p "$DB_PORT" -U "$PGUSER" -d "$DB_NAME" -Fc --no-owner --no-acl -f "$DUMP_FILE"

BYTES=$(stat -c%s "$DUMP_FILE")
SHA256=$(sha256sum "$DUMP_FILE" | awk '{print $1}')

cat > "$MANIFEST_FILE" <<EOF
{
  "backup_id": "${BACKUP_ID}",
  "database": "${DB_NAME}",
  "s3_bucket": "${ARTIFACTS_BUCKET}",
  "s3_dump_key": "${BASE}/tenetrag.dump",
  "dump_sha256": "${SHA256}",
  "dump_bytes": ${BYTES},
  "embedding_model_id": "titan",
  "embedding_dimensions": 1024
}
EOF


cp "$MANIFEST_FILE" "$LATEST_FILE"

aws s3 cp "$DUMP_FILE" "s3://${ARTIFACTS_BUCKET}/${BASE}/tenetrag.dump" --region "$AWS_REGION"
aws s3 cp "$MANIFEST_FILE" "s3://${ARTIFACTS_BUCKET}/${BASE}/manifest.json" --region "$AWS_REGION"
aws s3 cp "$LATEST_FILE" "s3://${ARTIFACTS_BUCKET}/${PREFIX%/}/latest.json" --region "$AWS_REGION"

echo "BACKUP_OK ${BACKUP_ID} ${BYTES} bytes"