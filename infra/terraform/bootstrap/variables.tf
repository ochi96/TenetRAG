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
