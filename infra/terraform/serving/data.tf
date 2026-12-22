data "aws_caller_identity" "current" {}

data "aws_ssm_parameter" "vpc_id" {
  name = "${var.ssm_prefix}/network/vpc_id"
}

data "aws_ssm_parameter" "public_subnet_ids" {
  name = "${var.ssm_prefix}/network/public_subnet_ids"
}

data "aws_ssm_parameter" "private_workload_subnet_ids" {
  name = "${var.ssm_prefix}/network/private_workload_subnet_ids"
}

data "aws_ssm_parameter" "db_sg_id" {
  name = "${var.ssm_prefix}/db/security_group_id"
}

data "aws_ssm_parameter" "db_secret_arn" {
  name = "${var.ssm_prefix}/db/secret_arn"
}

data "aws_ssm_parameter" "ecr_repositories_json" {
  name = "${var.ssm_prefix}/bootstrap/ecr/repositories_json"
}

data "aws_ssm_parameter" "ecs_cluster_name" {
  name = "${var.ssm_prefix}/bootstrap/ecs/cluster_name"
}


locals {
  vpc_id          = trimspace(data.aws_ssm_parameter.vpc_id.value)
  public_subnets  = jsondecode(data.aws_ssm_parameter.public_subnet_ids.value)
  private_subnets = jsondecode(data.aws_ssm_parameter.private_workload_subnet_ids.value)
  db_sg_id        = trimspace(data.aws_ssm_parameter.db_sg_id.value)
  db_secret_arn   = trimspace(data.aws_ssm_parameter.db_secret_arn.value)

  ecr_repositories = jsondecode(data.aws_ssm_parameter.ecr_repositories_json.value)
  api_ecr_url      = trimspace(local.ecr_repositories[var.ecr_repo_key])
  image_uri        = "${local.api_ecr_url}:${var.image_tag}"

  ecs_cluster_name = trimspace(data.aws_ssm_parameter.ecs_cluster_name.value)

  common_tags = merge(
    {
      Project   = "tenetrag"
      Service   = "rag-serving"
      ManagedBy = "terraform"
    },
    var.tags
  )
}
