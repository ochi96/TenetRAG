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
  type        = number
  default     = 8000
  description = "Port exposed by the RAG ECS container."
}

variable "health_check_path" {
  type        = string
  default     = "/health"
  description = "HTTP health check path on the RAG API."
}

variable "tags" {
  type    = map(string)
  default = {}
}
