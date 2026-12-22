
data "aws_caller_identity" "current" {}

# --- Network Outputs from SSM ---
data "aws_ssm_parameter" "vpc_id" {
  name = "${var.ssm_prefix}/network/vpc_id"
}

data "aws_ssm_parameter" "private_workload_subnet_ids" {
  name = "${var.ssm_prefix}/network/private_workload_subnet_ids"
}

data "aws_ssm_parameter" "public_subnet_ids" {
  name = "${var.ssm_prefix}/network/public_subnet_ids"
}

# --- Database Outputs from SSM ---
data "aws_ssm_parameter" "db_security_group_id" {
  name = "${var.ssm_prefix}/db/security_group_id"
}

data "aws_ssm_parameter" "db_secret_arn" {
  name = "${var.ssm_prefix}/db/secret_arn"
}

# --- Bootstrap Outputs from SSM (explicitly targeting the 'worker' ECR repo) ---
data "aws_ssm_parameter" "ecr_repositories_json" {
  name = "${var.ssm_prefix}/bootstrap/ecr/repositories_json"
}

data "aws_ssm_parameter" "doc_uploads_bucket_name" {
  name = "${var.ssm_prefix}/bootstrap/buckets/doc_uploads_name"
}

data "aws_ssm_parameter" "doc_uploads_bucket_arn" {
  name = "${var.ssm_prefix}/bootstrap/buckets/doc_uploads_arn"
}

data "aws_ssm_parameter" "ecs_cluster_name" {
  name = "${var.ssm_prefix}/bootstrap/ecs/cluster_name"
}


locals {
  name_prefix = "${var.project_name}-${var.environment}"
  ssm_base    = trim(var.ssm_prefix, "/")

  vpc_id               = trimspace(data.aws_ssm_parameter.vpc_id.value)
  db_security_group_id = trimspace(data.aws_ssm_parameter.db_security_group_id.value)
  db_secret_arn        = trimspace(data.aws_ssm_parameter.db_secret_arn.value)

  ecr_repositories    = jsondecode(data.aws_ssm_parameter.ecr_repositories_json.value)
  worker_ecr_repo_url = trimspace(local.ecr_repositories[var.worker_ecr_repo_key])
  worker_image_uri    = "${local.worker_ecr_repo_url}:${var.worker_image_tag}"

  doc_uploads_bucket_name = trimspace(data.aws_ssm_parameter.doc_uploads_bucket_name.value)
  doc_uploads_bucket_arn  = trimspace(data.aws_ssm_parameter.doc_uploads_bucket_arn.value)

  ecs_cluster_name = trimspace(data.aws_ssm_parameter.ecs_cluster_name.value)

  target_subnet_ids = (
    var.use_public_subnets
    ? jsondecode(data.aws_ssm_parameter.public_subnet_ids.value)
    : jsondecode(data.aws_ssm_parameter.private_workload_subnet_ids.value)
  )

  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Layer       = "ingestion"
      ManagedBy   = "terraform"
    },
    var.tags
  )
}
