variable "aws_region" {
  description = "AWS region for ingestion infrastructure"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project prefix used for naming resources"
  type        = string
  default     = "tenetrag"
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "vpc_id" {
  description = "Target VPC ID where the ingestion worker runs"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs for the ECS Fargate ingestion service"
  type        = list(string)
}

variable "ingestion_worker_image" {
  description = "Container image URI for the ingestion worker"
  type        = string
}

variable "worker_cpu" {
  description = "Fargate task CPU units"
  type        = number
  default     = 512
}

variable "worker_memory" {
  description = "Fargate task memory in MiB"
  type        = number
  default     = 1024
}

variable "worker_desired_count" {
  description = "Desired number of running ingestion worker tasks"
  type        = number
  default     = 1
}

variable "s3_raw_prefix" {
  description = "S3 key prefix that triggers ingestion events"
  type        = string
  default     = "raw/"
}

variable "sqs_visibility_timeout_seconds" {
  description = "SQS visibility timeout (should exceed max document processing time)"
  type        = number
  default     = 300
}

variable "dlq_max_receive_count" {
  description = "Number of failed receives before moving a message to the DLQ"
  type        = number
  default     = 3
}

variable "db_secret_arn" {
  description = "Optional Secrets Manager ARN holding database credentials for ingestion"
  type        = string
  default     = ""
}

variable "app_env_vars" {
  description = "Non-sensitive application config map (including embedding provider/model settings in code config)"
  type        = map(string)
  default     = {}
}

variable "tags" {
  description = "Common tags applied to resources"
  type        = map(string)
  default     = {}
}
