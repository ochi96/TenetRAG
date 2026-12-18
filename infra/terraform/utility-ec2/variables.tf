variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "ssm_prefix" {
  type    = string
  default = "/tenetrag/dev"
}

variable "instance_type" {
  type    = string
  default = "t4g.micro"
}

variable "name" {
  type    = string
  default = "tenetrag-dev-utility-ec2"
}

variable "tags" {
  type = map(string)
  default = {
    Project     = "tenetrag"
    Environment = "dev"
    ManagedBy   = "terraform"
    Purpose     = "ephemeral-db-admin"
  }
}

variable "schema_bucket_name" {
  type        = string
  description = "S3 bucket name holding schema.sql / apply_schema_2.py."
}

variable "schema_key_prefix" {
  type        = string
  default     = ""
  description = "Optional key prefix inside the bucket (e.g., migrations/). Leave empty for the whole bucket."
}
