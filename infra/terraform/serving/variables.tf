variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region for the serving stack."
}

variable "ssm_prefix" {
  type        = string
  default     = "/tenetrag/dev"
  description = "SSM Parameter Store prefix for shared infra outputs."
}

variable "name" {
  type        = string
  default     = "tenetrag-dev-rag"
  description = "Resource naming prefix for the serving stack."
}

variable "image_tag" {
  type        = string
  default     = "latest"
  description = "Container image tag to deploy from the ECR api repository."
}

variable "container_port" {
  type        = number
  default     = 8000
  description = "Port exposed by the RAG API container."
}

variable "task_cpu" {
  type        = string
  default     = "1024"
  description = "Fargate task CPU units."
}

variable "task_memory" {
  type        = string
  default     = "2048"
  description = "Fargate task memory in MiB."
}

variable "log_retention_days" {
  type        = number
  default     = 14
  description = "CloudWatch log retention in days."
}

variable "stop_timeout_seconds" {
  type        = number
  default     = 60
  description = "Graceful shutdown timeout for ECS tasks."
}

variable "min_capacity" {
  type        = number
  default     = 0
  description = "Minimum (and initial desired) Fargate task count."
}

variable "max_capacity" {
  type        = number
  default     = 4
  description = "Maximum Fargate task count for autoscaling."
}

variable "alb_requests_target_value" {
  type        = number
  default     = 50
  description = "Target ALBRequestCountPerTarget for autoscaling."
}

variable "scale_out_cooldown_seconds" {
  type        = number
  default     = 60
  description = "Cooldown in seconds before scaling out again."
}

variable "scale_in_cooldown_seconds" {
  type        = number
  default     = 300
  description = "Cooldown in seconds before scaling in again."
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Additional tags applied to stack resources."
}

variable "ecr_repo_key" {
  type        = string
  default     = "api"
  description = "Key inside bootstrap/ecr/repositories_json for the serving image."
}
