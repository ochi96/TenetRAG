variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "ssm_prefix" {
  type    = string
  default = "/tenetrag/dev"
}

variable "secret_name" {
  type    = string
  default = "tenetrag/dev/db/credentials"
}

variable "db_identifier" {
  type    = string
  default = "tenetrag-dev-pg"
}

variable "db_name" {
  type    = string
  default = "tenetrag"
}

variable "db_username" {
  type    = string
  default = "tenetrag_admin"
}

variable "engine_version" {
  type    = string
  default = "18.3"
}

variable "instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "allocated_storage" {
  type    = number
  default = 20
}

# variable "private_subnet_ids" {
#   type        = list(string)
#   description = "Two private subnet IDs from the networking layer."
# }

variable "allowed_security_group_ids" {
  type        = list(string)
  description = "Security group IDs (e.g., ECS worker SG) allowed to connect on port 5432."
  default     = []
}

variable "skip_final_snapshot" {
  type    = bool
  default = true
}

variable "tags" {
  type = map(string)
  default = {
    Project     = "tenetrag"
    Environment = "dev"
    ManagedBy   = "terraform"
  }
}
