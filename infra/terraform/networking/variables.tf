variable "project_name" {
  type        = string
  default     = "tenetrag"
  description = "Project identifier used in resource naming and tags."
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Deployment environment name (e.g., dev, staging, prod)."
}

variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region for the VPC and networking resources."
}

variable "vpc_cidr" {
  type        = string
  default     = "10.20.0.0/16"
  description = "IPv4 CIDR block for the VPC."
}

variable "azs" {
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
  description = "Availability zones to span (one public, one private_workload, and one private_db subnet per AZ)."

  validation {
    condition     = length(var.azs) >= 2
    error_message = "Provide at least two availability zones for RDS subnet group and ALB requirements."
  }
}

variable "enable_nat_gateway" {
  type        = bool
  default     = true
  description = "Whether to provision NAT Gateway(s) and default egress routes for private_workload subnets."
}

variable "one_nat_gateway_per_az" {
  type        = bool
  default     = false
  description = "When true, creates one NAT Gateway per AZ for HA; when false, shares a single NAT Gateway to cut dev costs."
}

variable "serving_port" {
  type        = number
  default     = 8000
  description = "Container/target port exposed by the ECS serving API."

  validation {
    condition     = var.serving_port > 0 && var.serving_port <= 65535
    error_message = "serving_port must be a valid TCP port."
  }
}

variable "db_port" {
  type        = number
  default     = 5432
  description = "PostgreSQL port used for RDS / RDS Proxy security group rules."

  validation {
    condition     = var.db_port > 0 && var.db_port <= 65535
    error_message = "db_port must be a valid TCP port."
  }
}

variable "ssm_prefix" {
  type        = string
  default     = "/tenetrag/dev"
  description = "SSM Parameter Store prefix for published network and security group contracts."
}

variable "publish_ssm_parameters" {
  type        = bool
  default     = true
  description = "Whether to write networking outputs to SSM Parameter Store."
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Additional tags merged onto all networking resources."
}
