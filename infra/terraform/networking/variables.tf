variable "aws_region" {
  description = "AWS region where the VPC and networking layer are provisioned"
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

variable "vpc_cidr" {
  description = "IPv4 CIDR block for the VPC (use non-overlapping CIDRs per environment)"
  type        = string
  default     = "10.10.0.0/16"
}

variable "az_count" {
  description = "Number of Availability Zones to span (2 or 3 recommended)"
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 4
    error_message = "az_count must be between 2 and 4."
  }
}

variable "public_subnet_cidrs" {
  description = "Optional explicit CIDRs for public subnets; derived automatically from vpc_cidr if empty"
  type        = list(string)
  default     = []
}

variable "private_subnet_cidrs" {
  description = "Optional explicit CIDRs for private workload subnets; derived automatically from vpc_cidr if empty"
  type        = list(string)
  default     = []
}

variable "database_subnet_cidrs" {
  description = "Optional explicit CIDRs for isolated database subnets; derived automatically from vpc_cidr if empty"
  type        = list(string)
  default     = []
}

variable "single_nat_gateway" {
  description = "When true, provisions a single NAT Gateway (cost-efficient for dev); set false in prod for per-AZ HA"
  type        = bool
  default     = true
}

variable "enable_s3_gateway_endpoint" {
  description = "Whether to create an S3 Gateway VPC Endpoint on private route tables"
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Whether to enable VPC Flow Logs sent to CloudWatch Logs"
  type        = bool
  default     = true
}

variable "flow_log_retention_days" {
  description = "CloudWatch log retention in days for VPC Flow Logs"
  type        = number
  default     = 30
}

variable "tags" {
  description = "Additional tags applied to all networking resources"
  type        = map(string)
  default     = {}
}
