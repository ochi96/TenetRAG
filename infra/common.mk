SHELL := /bin/bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c

ENV ?= dev
REGION ?= us-east-1
DB_NAME ?= tenetrag
BACKUP_PREFIX ?= db-backups
TF_BASE ?= terraform
SCHEMA_FOLDER ?= deployment/database/apply_schema/

SSM_PREFIX := /tenetrag/$(ENV)
TF_VARS := -var="env=$(ENV)" -var="region=$(REGION)"