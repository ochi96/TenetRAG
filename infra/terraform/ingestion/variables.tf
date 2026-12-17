variable "aws_region" {
  description = "AWS region for the ingestion pipeline"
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

# --- Remote State Coordinates for Layers 1 & 2 ---
variable "networking_state_bucket" {
  description = "S3 bucket storing Layer 1 (networking) Terraform state"
  type        = string
}

variable "networking_state_key" {
  description = "S3 key for Layer 1 (networking) Terraform state"
  type        = string
  default     = "tenetrag/dev/networking/terraform.tfstate"
}

variable "networking_state_region" {
  description = "AWS region of Layer 1 Terraform state bucket"
  type        = string
  default     = "us-east-1"
}

variable "database_state_bucket" {
  description = "S3 bucket storing Layer 2 (database) Terraform state"
  type        = string
}

variable "database_state_key" {
  description = "S3 key for Layer 2 (database) Terraform state"
  type        = string
  default     = "tenetrag/dev/database/terraform.tfstate"
}

variable "database_state_region" {
  description = "AWS region of Layer 2 Terraform state bucket"
  type        = string
  default     = "us-east-1"
}

# --- S3 & SQS Ingestion Buffering ---
variable "s3_event_filter_prefix" {
  description = "S3 object key prefix that triggers ingestion events"
  type        = string
  default     = "uploads/"
}

variable "sqs_visibility_timeout_seconds" {
  description = "SQS visibility timeout (should exceed max ingestion task runtime)"
  type        = number
  default     = 300
}

variable "sqs_max_receive_count" {
  description = "Number of failed delivery attempts before moving message to DLQ"
  type        = number
  default     = 3
}

# --- ECS Fargate Spot Worker & Queue Auto-Scaling ---
# variable "worker_container_image" {
#   description = "Container image URI for the ingestion worker (e.g., ECR image URL)"
#   type        = string
# }

variable "worker_cpu" {
  description = "Fargate task CPU units (e.g., 512 = 0.5 vCPU, 1024 = 1 vCPU)"
  type        = number
  default     = 512
}

variable "worker_memory" {
  description = "Fargate task memory in MiB (e.g., 1024 = 1 GB, 2048 = 2 GB)"
  type        = number
  default     = 1024
}

variable "min_worker_tasks" {
  description = "Minimum Fargate Spot worker tasks (0 for zero idle compute)"
  type        = number
  default     = 0
}

variable "max_worker_tasks" {
  description = "Maximum Fargate Spot worker tasks during queue spikes"
  type        = number
  default     = 4
}

variable "queue_scale_out_threshold" {
  description = "Visible SQS message count that triggers scaling out from 0"
  type        = number
  default     = 1
}

variable "log_retention_days" {
  description = "CloudWatch log group retention period in days"
  type        = number
  default     = 14
}

variable "tags" {
  description = "Additional tags applied to all ingestion resources"
  type        = map(string)
  default     = {}
}

variable "worker_image_tag" {
  description = "Image tag or digest (e.g., sha-f078f7c or sha256:...) to deploy for the ingestion worker"
  type        = string
  default     = "latest"
}


# --- Bootstrap Remote State ---
variable "bootstrap_state_bucket" {
  description = "S3 bucket name storing the bootstrap Terraform state (and ECR outputs)"
  type        = string
}

variable "bootstrap_state_key" {
  description = "S3 state key for the bootstrap layer"
  type        = string
  default     = "tenetrag/dev/bootstrap/terraform.tfstate"
}

variable "bootstrap_state_region" {
  description = "AWS region of the S3 bucket storing the bootstrap Terraform state"
  type        = string
  default     = "us-east-1"
}
