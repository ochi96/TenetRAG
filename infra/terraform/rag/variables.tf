variable "project_name" {
  type    = string
  default = "tenetrag"
}

variable "environment" {
  type    = string
  default = "dev"
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "ssm_prefix" {
  type    = string
  default = "/tenetrag/dev"
}

variable "rag_port" {
  type    = number
  default = 8000
}

variable "task_cpu" {
  type    = number
  default = 512
}

variable "task_memory" {
  type    = number
  default = 1024
}

variable "desired_count" {
  type    = number
  default = 0
}

variable "log_retention_days" {
  type    = number
  default = 14
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "rag_image_tag" {
  description = "Docker image tag in the bootstrap ECR 'rag' repository to run (e.g., 'latest' or a git SHA)."
  type        = string
  default     = "latest"
}

variable "rag_ecr_repo_key" {
  description = "Key inside bootstrap's ecr/repositories_json map pointing to the ingestion rag ECR repository URL."
  type        = string
  default     = "rag"
}

