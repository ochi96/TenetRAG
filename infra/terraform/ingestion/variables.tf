variable "aws_region" {
  description = "AWS region where the ingestion stack will be deployed."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Short project identifier used as a prefix for resource names and tags."
  type        = string
  default     = "tenetrag"
}

variable "worker_ecr_repo_key" {
  description = "Key inside bootstrap's ecr/repositories_json map pointing to the ingestion worker ECR repository URL."
  type        = string
  default     = "worker"
}

variable "environment" {
  description = "Deployment environment name (e.g., dev, staging, prod)."
  type        = string
  default     = "dev"
}

variable "ssm_prefix" {
  description = "Base SSM Parameter Store path where bootstrap, network, and database outputs live."
  type        = string
  default     = "/tenetrag/dev"
}

# --- S3 Trigger & SQS Queue Buffering ---
variable "s3_event_filter_prefix" {
  description = "S3 object key prefix in the doc_uploads bucket that triggers ingestion events (e.g., 'uploads/')."
  type        = string
  default     = "uploads/"
}

variable "sqs_visibility_timeout_seconds" {
  description = "How long (in seconds) an SQS message stays hidden after a worker picks it up. Set higher than your worst-case single-document ingestion time."
  type        = number
  default     = 300
}

variable "sqs_max_receive_count" {
  description = "Number of failed processing attempts before SQS moves a message to the Dead-Letter Queue (DLQ)."
  type        = number
  default     = 3
}

variable "sqs_message_retention_seconds" {
  description = "How long (in seconds) unprocessed messages stay in the main ingestion queue (default: 4 days)."
  type        = number
  default     = 345600
}

# --- ECS Fargate Worker Configuration ---
variable "worker_image_tag" {
  description = "Docker image tag in the bootstrap ECR 'worker' repository to run (e.g., 'latest' or a git SHA)."
  type        = string
  default     = "latest"
}

variable "worker_cpu" {
  description = "Fargate task CPU units (256 = 0.25 vCPU, 512 = 0.5 vCPU, 1024 = 1 vCPU)."
  type        = number
  default     = 512
}

variable "worker_memory" {
  description = "Fargate task memory in MiB (must be valid for the chosen worker_cpu; e.g., 1024 MiB for 512 CPU)."
  type        = number
  default     = 1024
}

variable "desired_count" {
  description = "Number of ECS worker tasks to run continuously. Keep at 0 for manual run-task smoke tests or scale-to-zero dev."
  type        = number
  default     = 0
}

# variable "assign_public_ip" {
#   description = "Whether to assign a public IP to the Fargate task. Set to true only if placing tasks in public subnets without NAT/VPC endpoints."
#   type        = bool
#   default     = false
# }

# variable "use_public_subnets" {
#   description = "Set to true to run Fargate tasks in public subnets temporarily (to avoid NAT/endpoint costs). Leave false for private workload subnets."
#   type        = bool
#   default     = false
# }

variable "embedding_provider" {
  description = "Embedding backend passed to worker.py (e.g., 'bedrock' or 'local')."
  type        = string
  default     = "bedrock"
}

variable "log_level" {
  description = "Logging verbosity passed to worker.py (DEBUG, INFO, WARNING, ERROR)."
  type        = string
  default     = "INFO"
}

variable "log_retention_days" {
  description = "Number of days to keep worker CloudWatch logs."
  type        = number
  default     = 14
}

variable "tags" {
  description = "Extra tags applied to all resources in this ingestion stack."
  type        = map(string)
  default     = {}
}
