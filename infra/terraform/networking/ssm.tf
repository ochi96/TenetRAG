variable "ssm_prefix" {
  type        = string
  default     = "/tenetrag/dev"
  description = "SSM Parameter Store prefix for environment/project config."
}

variable "publish_ssm_parameters" {
  type        = bool
  default     = true
  description = "Whether to publish networking outputs into SSM Parameter Store."
}

locals {
  network_ssm_params = {
    "${var.ssm_prefix}/network/vpc_id" = {
      value       = aws_vpc.main.id
      description = "VPC ID for TenetRAG"
    }
    "${var.ssm_prefix}/network/public_subnet_ids" = {
      value       = jsonencode(values(aws_subnet.public)[*].id)
      description = "JSON-encoded list of public subnet IDs (one per AZ)"
    }
    "${var.ssm_prefix}/network/private_workload_subnet_ids" = {
      value       = jsonencode(values(aws_subnet.public)[*].id)
      description = "JSON-encoded list of private workload subnet IDs (one per AZ)"
    }
    "${var.ssm_prefix}/network/private_db_subnet_ids" = {
      value       = jsonencode(values(aws_subnet.database)[*].id)
      description = "JSON-encoded list of private DB subnet IDs (one per AZ)"
    }
    "${var.ssm_prefix}/network/workload_security_group_id" = {
      value       = aws_security_group.workload.id
      description = "Security group ID for ECS/workload tasks"
    }
  }
}

resource "aws_ssm_parameter" "network" {
  for_each = var.publish_ssm_parameters ? local.network_ssm_params : {}

  name        = each.key
  type        = "String"
  tier        = "Standard"
  value       = each.value.value
  description = each.value.description
  overwrite   = true

  tags = merge(var.tags, {
    Layer = "networking"
  })
}
