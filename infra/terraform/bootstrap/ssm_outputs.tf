locals {
  bootstrap_ssm_prefix = "${trim(var.ssm_prefix, "/")}/bootstrap"

  layer_state_keys = {
    bootstrap = "${var.env}/bootstrap/terraform.tfstate"
    network   = "${var.env}/network/terraform.tfstate"
    database  = "${var.env}/database/terraform.tfstate"
    utility   = "${var.env}/utility/terraform.tfstate"
    ingestion = "${var.env}/ingestion/terraform.tfstate"
  }

  ecr_repo_params = merge([
    for k, repo in aws_ecr_repository.repos : {
      "ecr/${k}/repository_url" = repo.repository_url
      "ecr/${k}/repository_arn" = repo.arn
    }
  ]...)

  ecr_repo_urls_map = {
    for k, repo in aws_ecr_repository.repos : k => repo.repository_url
  }

  bootstrap_string_params = {
    "ecr/repositories_json"    = jsonencode(local.ecr_repo_urls_map)
    "state/bucket_name"        = local.state_bucket_name
    "state/keys_json"          = jsonencode(local.layer_state_keys)
    "buckets/doc_uploads_name" = aws_s3_bucket.doc_uploads.bucket
    "buckets/doc_uploads_arn"  = aws_s3_bucket.doc_uploads.arn
    "buckets/db_schema_name"   = aws_s3_bucket.db_schema.bucket
    "buckets/db_schema_arn"    = aws_s3_bucket.db_schema.arn
    "ecs/cluster_name"         = aws_ecs_cluster.project.name
    "ecs/cluster_arn"          = aws_ecs_cluster.project.arn
    "artifacts/bucket_name"    = aws_s3_bucket.artifacts.bucket
    "artifacts/bucket_arn"     = aws_s3_bucket.artifacts.arn
  }

  # ecs_cluster_params = {
  #   "ecs/cluster_name" = aws_ecs_cluster.project.name
  #   "ecs/cluster_arn"  = aws_ecs_cluster.project.arn
  # }
}

resource "aws_ssm_parameter" "bootstrap" {
  for_each = local.bootstrap_string_params

  name  = "/${local.bootstrap_ssm_prefix}/${each.key}"
  type  = "String"
  value = each.value
  tags  = var.tags
}

