
data "aws_ssm_parameter" "vpc_id" {
  name = "${var.ssm_prefix}/network/vpc_id"
}

data "aws_ssm_parameter" "public_subnet_ids" {
  name = "${var.ssm_prefix}/network/public_subnet_ids"
}

data "aws_ssm_parameter" "alb_sg_id" {
  name = "${var.ssm_prefix}/network/alb_security_group_id"
}

locals {
  name_prefix       = "${var.project_name}-${var.environment}"
  vpc_id            = trimspace(data.aws_ssm_parameter.vpc_id.value)
  public_subnet_ids = jsondecode(data.aws_ssm_parameter.public_subnet_ids.value)
  alb_sg_id         = trimspace(data.aws_ssm_parameter.alb_sg_id.value)

  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Layer       = "web"
      ManagedBy   = "terraform"
    },
    var.tags
  )
}
