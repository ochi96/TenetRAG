# Database Layer (`infra/terraform/database`)

Provisions the shared **Aurora PostgreSQL** + `pgvector` persistence layer consumed by `ingestion`, `retrieval`, and `generation`, pulling VPC, subnet, and security group IDs from **Layer 1 (`networking`)** via `terraform_remote_state`.

## Design Decisions

* **Aurora PostgreSQL Serverless v2:** Scales compute capacity automatically (`serverless_min_capacity` to `serverless_max_capacity` ACUs) while keeping relational ACLs (`tenant_acls`), full-text `tsvector` indexes, and `pgvector` embeddings in one transactional store.
* **RDS Proxy (`enable_rds_proxy`):** Pools connections across stateless ECS Fargate tasks so concurrent ingestion workers and query containers do not exhaust database connection limits.
* **TLS Enforced (`rds.force_ssl = 1`):** Requires encrypted TLS connections from all application containers.
* **Secrets Manager Handoff:** Stores generated credentials in AWS Secrets Manager and exports `db_secret_arn` rather than plain-text passwords in outputs.
* **Post-Provisioning Schema Initialization:** After `terraform apply`, run `CREATE EXTENSION IF NOT EXISTS vector;` and apply `src/ingestion/schema.sql` against the writer endpoint from a private bastion/ECS task.

## Outputs Consumed by Downstream Layers

* `db_proxy_endpoint`, `db_cluster_endpoint`, `db_reader_endpoint`, `db_port`, `db_name`
* `db_secret_arn`
* `database_security_group_id`