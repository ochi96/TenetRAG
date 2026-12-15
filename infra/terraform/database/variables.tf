variable "aws_region" {
  description = "AWS region for the database layer"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project prefix used for resource naming"
  type        = string
  default     = "tenetrag"
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

# --- Layer 1 (Networking) Remote State Inputs ---
variable "networking_state_bucket" {
  description = "S3 bucket storing Layer 1 (networking) Terraform state"
  type        = string
}

variable "networking_state_key" {
  description = "S3 object key for Layer 1 (networking) Terraform state"
  type        = string
  default     = "tenetrag/dev/networking/terraform.tfstate"
}

variable "networking_state_region" {
  description = "AWS region of the Layer 1 Terraform state bucket"
  type        = string
  default     = "us-east-1"
}

# --- Database Engine & Capacity Settings ---
variable "database_name" {
  description = "Initial PostgreSQL database name"
  type        = string
  default     = "tenetrag"
}

variable "master_username" {
  description = "Master PostgreSQL username"
  type        = string
  default     = "tenetrag_admin"
}

variable "engine_version" {
  description = "Aurora PostgreSQL engine version supporting pgvector 0.8+"
  type        = string
  default     = "16.8"
}

variable "serverless_min_capacity" {
  description = "Minimum Aurora Serverless v2 capacity in ACUs (0.5 minimum)"
  type        = number
  default     = 0.5
}

variable "serverless_max_capacity" {
  description = "Maximum Aurora Serverless v2 capacity in ACUs"
  type        = number
  default     = 4.0
}

variable "reader_count" {
  description = "Number of read-replica instances (0 for dev cost savings, >=1 for prod HA/read scaling)"
  type        = number
  default     = 0
}

variable "backup_retention_days" {
  description = "Automated backup retention period in days"
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Protect cluster from accidental deletion (enable in prod)"
  type        = bool
  default     = false
}

variable "skip_final_snapshot" {
  description = "Skip final snapshot on destroy (true for dev, false for prod)"
  type        = bool
  default     = true
}

variable "enable_rds_proxy" {
  description = "Provision Amazon RDS Proxy in front of Aurora for connection pooling across ECS tasks"
  type        = bool
  default     = true
}

variable "tags" {
  description = "Additional tags applied to all database resources"
  type        = map(string)
  default     = {}
}
