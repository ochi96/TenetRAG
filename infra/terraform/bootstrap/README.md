# Bootstrap Layer (`infra/terraform/bootstrap`)

Creates the shared S3 bucket used to store Terraform remote state and `.tflock` lockfiles for all downstream layers (`networking`, `database`, `ingestion`, and `rag`).

## Design Decisions

* **Local State for Bootstrap:** Keeps a small local `terraform.tfstate` in `infra/terraform/bootstrap/` (commit or back up securely) because it creates the bucket that other layers use as their remote backend.
* **S3 Native Locking (`use_lockfile = true`):** Relies on S3 conditional writes for `.tflock` lockfiles (Terraform 1.10+), avoiding a separate DynamoDB lock table.
* **Hardening:** Enables bucket versioning for state rollback, AES-256 default encryption, public access blocks, and a bucket policy denying non-TLS (`aws:SecureTransport = false`) requests.