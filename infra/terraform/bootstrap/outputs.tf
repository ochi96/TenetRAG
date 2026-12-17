output "state_bucket_name" {
  description = "S3 bucket name for Terraform remote state across all layers"
  value       = aws_s3_bucket.tfstate.bucket
}

output "state_bucket_arn" {
  description = "S3 bucket ARN for IAM policies"
  value       = aws_s3_bucket.tfstate.arn
}

output "state_bucket_region" {
  description = "AWS region of the Terraform state bucket"
  value       = var.aws_region
}

output "layer_state_keys" {
  description = "Recommended S3 state keys per layer and environment"
  value = {
    networking = "tenetrag/dev/networking/terraform.tfstate"
    database   = "tenetrag/dev/database/terraform.tfstate"
    ingestion  = "tenetrag/dev/ingestion/terraform.tfstate"
    rag        = "tenetrag/dev/rag/terraform.tfstate"
  }
}

output "ecr_repository_urls" {
  description = "Map of image key to ECR repository URL"
  value       = { for k, repo in aws_ecr_repository.images : k => repo.repository_url }
}

output "ecr_repository_arns" {
  description = "Map of image key to ECR repository ARN"
  value       = { for k, repo in aws_ecr_repository.images : k => repo.arn }
}
