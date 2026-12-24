include common.mk

# auto | always | never
RESTORE_MODE ?= auto

.PHONY: help net-up utility-up db-up db-prepare \
        ingest-up ingest-run up-ingest \
        rag-up up-rag \
        backup restore

help:
	@echo "Targets: up-ingest | up-rag | net-up | utility-up | db-up | backup | restore"

# --- Foundation (utility decoupled from db for SSM/S3 work; db-prepare gates on both) ---
net-up:
	terraform -chdir=$(TF_BASE)/networking apply -auto-approve


db-up: net-up
	terraform -chdir=$(TF_BASE)/db apply -auto-approve

utility-up: net-up
	terraform -chdir=$(TF_BASE)/utility apply -auto-approve

db-prepare: utility-up db-up
	@BUCKET=$$(aws ssm get-parameter --region "$(REGION)" --name "$(SSM_PREFIX)/bootstrap/artifacts/bucket_name" --query Parameter.Value --output text)
	@HAS_LATEST=0
	@if aws s3 ls "s3://$${BUCKET}/$(BACKUP_PREFIX)/latest.json" --region "$(REGION)" >/dev/null 2>&1; then HAS_LATEST=1; fi
	@if [ "$(RESTORE_MODE)" = "never" ]; then \
		echo "RESTORE_MODE=never; applying schema.sql"; \
		$(MAKE) -f Makefile.up schema-apply; \
	elif [ "$${HAS_LATEST}" -eq 1 ]; then \
		echo "Found latest.json; restoring DB..."; \
		python3 deployment/database/restore/db_restore.py --region "$(REGION)" --env "$(ENV)" --db-name "$(DB_NAME)" --prefix "$(BACKUP_PREFIX)"; \
	elif [ "$(RESTORE_MODE)" = "always" ]; then \
		echo "ERROR: RESTORE_MODE=always but no latest.json found in s3://$${BUCKET}/$(BACKUP_PREFIX)/" >&2; \
		exit 1; \
	else \
		echo "No latest.json found; applying schema.sql"; \
		$(MAKE) -f Makefile.up schema-apply; \
	fi

schema-apply:
	@echo "Hook your SSM/psql schema runner here for $(SCHEMA_FOLDER)"

	@cd "$(SCHEMA_FOLDER)" && python3 run_schema.py

# --- Branch 1: Ingest ---
ingest-up: db-prepare
	terraform -chdir=$(TF_BASE)/ingest init -upgrade
	terraform -chdir=$(TF_BASE)/ingest apply -auto-approve $(TF_VARS)

ingest-run: ingest-up
	@echo "Trigger ECS ingestion task / job here"

up-ingest: ingest-run backup

# --- Branch 2: RAG ---
rag-up: db-prepare
	terraform -chdir=$(TF_BASE)/rag apply -auto-approve $(TF_VARS)

up-rag: rag-up

# --- DB helpers ---
backup:
	python3 deployment/scripts/db_backup.py --region "$(REGION)" --env "$(ENV)" --db-name "$(DB_NAME)" --prefix "$(BACKUP_PREFIX)"

restore:
	python3 deployment/scripts/db_restore.py --region "$(REGION)" --env "$(ENV)" --db-name "$(DB_NAME)" --prefix "$(BACKUP_PREFIX)"