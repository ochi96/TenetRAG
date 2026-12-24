#!/usr/bin/env bash
set -euo pipefail

: "${AWS_REGION:?}"
: "${SSM_PREFIX:?}"
: "${ARTIFACTS_BUCKET:?}"

DB_NAME="${DB_NAME:-tenetrag}"
DB_SSLMODE="${DB_SSLMODE:-require}"
PREFIX="${BACKUP_PREFIX:-db-backups}"
BACKUP_ID="${BACKUP_ID:-}"
EXPECTED_PG_MAJOR="${EXPECTED_PG_MAJOR:-18}"
ALLOW_DIRTY_RESTORE="${ALLOW_DIRTY_RESTORE:-0}"

if ! command -v pg_restore >/dev/null 2>&1; then
  echo "ERROR: pg_restore not found in PATH" >&2
  exit 1
fi

PG_RESTORE_MAJOR=$(pg_restore --version | awk '{print $NF}' | cut -d. -f1)
if [ "$PG_RESTORE_MAJOR" != "$EXPECTED_PG_MAJOR" ]; then
  echo "ERROR: expected pg_restore major version ${EXPECTED_PG_MAJOR}, got $(pg_restore --version)" >&2
  exit 1
fi

DB_HOST=$(aws ssm get-parameter --region "$AWS_REGION" --name "${SSM_PREFIX}/db/host" --query Parameter.Value --output text)
DB_PORT=$(aws ssm get-parameter --region "$AWS_REGION" --name "${SSM_PREFIX}/db/port" --query Parameter.Value --output text)
SECRET_ARN=$(aws ssm get-parameter --region "$AWS_REGION" --name "${SSM_PREFIX}/db/secret_arn" --query Parameter.Value --output text)
SECRET_JSON=$(aws secretsmanager get-secret-value --region "$AWS_REGION" --secret-id "$SECRET_ARN" --query SecretString --output text)

PGUSER=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["username"])' <<< "$SECRET_JSON")
PGPASSWORD=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["password"])' <<< "$SECRET_JSON")
export PGPASSWORD PGSSLMODE="$DB_SSLMODE"

WORKDIR=$(mktemp -d /tmp/tenetrag-restore-XXXXXX)
trap 'rm -rf "$WORKDIR"' EXIT

PREFIX_CLEAN="${PREFIX%/}"
MANIFEST_LOCAL="$WORKDIR/manifest.json"
DUMP_LOCAL="$WORKDIR/tenetrag.dump"

if [ -n "$BACKUP_ID" ]; then
  MANIFEST_KEY="${PREFIX_CLEAN}/${BACKUP_ID}/manifest.json"
  aws s3 cp "s3://${ARTIFACTS_BUCKET}/${MANIFEST_KEY}" "$MANIFEST_LOCAL" --region "$AWS_REGION"
else
  LATEST_LOCAL="$WORKDIR/latest.json"
  aws s3 cp "s3://${ARTIFACTS_BUCKET}/${PREFIX_CLEAN}/latest.json" "$LATEST_LOCAL" --region "$AWS_REGION"
  BACKUP_ID=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["backup_id"])' "$LATEST_LOCAL")
  MANIFEST_KEY="${PREFIX_CLEAN}/${BACKUP_ID}/manifest.json"
  aws s3 cp "s3://${ARTIFACTS_BUCKET}/${MANIFEST_KEY}" "$MANIFEST_LOCAL" --region "$AWS_REGION"
fi

DUMP_KEY=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["s3_dump_key"])' "$MANIFEST_LOCAL")
EXPECTED_SHA=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["dump_sha256"])' "$MANIFEST_LOCAL")

aws s3 cp "s3://${ARTIFACTS_BUCKET}/${DUMP_KEY}" "$DUMP_LOCAL" --region "$AWS_REGION"

ACTUAL_SHA=$(sha256sum "$DUMP_LOCAL" | awk '{print $1}')
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
  echo "ERROR: checksum mismatch for ${DUMP_KEY}: expected=${EXPECTED_SHA} actual=${ACTUAL_SHA}" >&2
  exit 1
fi

# Guard against accidentally clobbering a populated DB unless explicitly allowed.
if [ "$ALLOW_DIRTY_RESTORE" != "1" ]; then
  NON_EMPTY_TABLES=$(psql -h "$DB_HOST" -p "$DB_PORT" -U "$PGUSER" -d "$DB_NAME" -tAc "
    SELECT count(*)
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r','p');
  " 2>/dev/null || echo "0")
  if [ "${NON_EMPTY_TABLES:-0}" -gt 0 ]; then
    echo "ERROR: public schema already has ${NON_EMPTY_TABLES} tables. Set ALLOW_DIRTY_RESTORE=1 to overwrite." >&2
    exit 1
  fi
fi

# Restore schema + data. --clean/--if-exists are safe on empty DBs and handle re-runs when allowed.
# Note: extensions like vector are usually pre-installed or managed separately on RDS;
# if pg_restore errors on CREATE EXTENSION vector due to permissions, inspect stderr.
pg_restore \
  -h "$DB_HOST" \
  -p "$DB_PORT" \
  -U "$PGUSER" \
  -d "$DB_NAME" \
  --clean \
  --if-exists \
  --no-owner \
  --no-acl \
  "$DUMP_LOCAL"

psql -h "$DB_HOST" -p "$DB_PORT" -U "$PGUSER" -d "$DB_NAME" -c "\dt" -c "
  SELECT table_name,
         (xpath('/row/cnt/text()', query_to_xml(format('SELECT count(*) AS cnt FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text::int AS row_count
  FROM information_schema.tables
  WHERE table_schema = 'public' AND table_type = 'BASE TABLE'
  ORDER BY table_name;
"

echo "RESTORE_OK backup_id=${BACKUP_ID} dump_key=${DUMP_KEY}"