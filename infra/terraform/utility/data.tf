
data "aws_caller_identity" "current" {

}


data "aws_ssm_parameter" "public_subnet_ids" {
  name = "${var.ssm_prefix}/network/public_subnet_ids"
}

data "aws_ssm_parameter" "utility_security_group_id" {
  name = "${var.ssm_prefix}/network/utility_security_group_id"
}


data "aws_ssm_parameter" "db_schema_bucket" {
  name = "${var.ssm_prefix}/bootstrap/buckets/db_schema_name"

}

data "aws_ssm_parameter" "db_schema_bucket_arn" {
  name = "${var.ssm_prefix}/bootstrap/buckets/db_schema_arn"

}


data "aws_ssm_parameter" "artifacts_bucket_arn" {
  name = "${var.ssm_prefix}/bootstrap/artifacts/bucket_arn"
}



data "aws_ami" "al2023_arm64" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-6.1-arm64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  ssm_base                  = trim(var.ssm_prefix, "/")
  public_subnet_ids         = jsondecode(data.aws_ssm_parameter.public_subnet_ids.value)
  target_subnet_id          = local.public_subnet_ids[0]
  utility_security_group_id = trimspace(data.aws_ssm_parameter.utility_security_group_id.value)
  schema_bucket_name        = trimspace(data.aws_ssm_parameter.db_schema_bucket.value)
  schema_bucket_arn         = trimspace(data.aws_ssm_parameter.db_schema_bucket_arn.value)
  artifacts_bucket_arn      = trimspace(data.aws_ssm_parameter.artifacts_bucket_arn.value)
}

locals {
  name_prefix = "${var.name}-${var.environment}"

  common_tags = merge(
    {
      Project     = var.name
      Environment = var.environment
      Layer       = "utility"
      ManagedBy   = "terraform"
    },
    var.tags
  )
}

