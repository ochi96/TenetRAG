variable "aws_region" {
  description = "AWS region for the shared Terraform state bucket"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project prefix used for naming the state bucket"
  type        = string
  default     = "tenetrag"
}

variable "prevent_destroy" {
  description = "Prevent accidental deletion of the state bucket via Terraform"
  type        = bool
  default     = false
}

variable "tags" {
  description = "Common tags applied to bootstrap resources"
  type        = map(string)
  default     = {}
}

variable "env" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "ecr_repositories" {
  description = "Map of logical image keys to ECR repository suffixes"
  type        = map(string)
  default = {
    worker = "worker",
    rag    = "rag",
    api    = "api"
  }
}

variable "ecr_image_tag_mutability" {
  description = "Tag mutability for ECR repositories (MUTABLE or IMMUTABLE)"
  type        = string
  default     = "MUTABLE"
}

variable "ecr_scan_on_push" {
  description = "Enable basic vulnerability scanning when images are pushed"
  type        = bool
  default     = true
}

variable "ecr_keep_tagged_images" {
  description = "Number of tagged images to retain per repository under lifecycle policy"
  type        = number
  default     = 5
}


variable "ssm_prefix" {
  description = "prefix for all ssm parameters"
  type        = string
  default     = "/tenetrag/dev"
}


variable "artifacts_bucket_name" {
  type        = string
  default     = "tenetrag-dev-artifacts"
  description = "Optional explicit S3 bucket name for persistent artifacts (db backups, manifests, eval reports). Defaults to tenetrag-<env>-artifacts-<account_id>."

  validation {
    condition     = var.artifacts_bucket_name == "" || can(regex("^[a-z0-9.-]{3,63}$", var.artifacts_bucket_name))
    error_message = "S3 bucket names must be lowercase, 3-63 characters, and contain only letters, numbers, dots, or hyphens."
  }
}

# variable "backup_retention_days" {
#   type        = number
#   default     = 30
#   description = "Number of days to retain noncurrent versions of objects under db-backups/."
# }
