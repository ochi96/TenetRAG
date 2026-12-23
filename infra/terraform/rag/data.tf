

data "aws_caller_identity" "current" {}

# --- Networking ---
data "aws_ssm_parameter" "private_workload_subnet_ids" {
  name = "${var.ssm_prefix}/network/private_workload_subnet_ids"
}

data "aws_ssm_parameter" "rag_sg_id" {
  name = "${var.ssm_prefix}/network/serving_security_group_id"
}

# --- Web (ALB Target Group) ---
# data "aws_ssm_parameter" "target_group_arn" {
#   name = "${var.ssm_prefix}/web/target_group_arn"
# }

# --- Database ---
data "aws_ssm_parameter" "db_secret_arn" {
  name = "${var.ssm_prefix}/db/secret_arn"
}

data "aws_ssm_parameter" "db_host" {
  name = "${var.ssm_prefix}/db/host"
}

data "aws_ssm_parameter" "db_port" {
  name = "${var.ssm_prefix}/db/port"
}

data "aws_ssm_parameter" "db_name" {
  name = "${var.ssm_prefix}/db/name"
}

# --- Bootstrap (ECR) ---
data "aws_ssm_parameter" "ecr_repositories_json" {
  name = "${var.ssm_prefix}/bootstrap/ecr/repositories_json"
}

# --- Bootstrap (Shared ECS Cluster) ---
data "aws_ssm_parameter" "ecs_cluster_name" {
  name = "${var.ssm_prefix}/bootstrap/ecs/cluster_name"
}

locals {
  name_prefix                 = "${var.project_name}-${var.environment}"
  private_workload_subnet_ids = jsondecode(data.aws_ssm_parameter.private_workload_subnet_ids.value)
  rag_sg_id                   = trimspace(data.aws_ssm_parameter.rag_sg_id.value)
  #   target_group_arn            = trimspace(data.aws_ssm_parameter.target_group_arn.value)
  db_secret_arn = trimspace(data.aws_ssm_parameter.db_secret_arn.value)

  ecr_repositories = jsondecode(data.aws_ssm_parameter.ecr_repositories_json.value)
  rag_ecr_repo_url = trimspace(local.ecr_repositories[var.rag_ecr_repo_key])
  rag_image_uri    = "${local.rag_ecr_repo_url}:${var.rag_image_tag}"

  ecs_cluster_name = trimspace(data.aws_ssm_parameter.ecs_cluster_name.value)


  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Layer       = "rag"
      ManagedBy   = "terraform"
    },
    var.tags
  )
}
