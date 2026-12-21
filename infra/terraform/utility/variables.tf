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
  default = "tenetrag-dev-utility"
}

variable "environment" {
  type    = string
  default = "dev"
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

