output "docs_bucket_name" {
  description = "S3 bucket name for raw and processed ingestion documents"
  value       = aws_s3_bucket.docs.bucket
}

output "docs_bucket_arn" {
  description = "S3 bucket ARN for downstream IAM policies or event rules"
  value       = aws_s3_bucket.docs.arn
}

output "raw_prefix" {
  description = "S3 prefix used for incoming document uploads"
  value       = var.s3_raw_prefix
}

output "ingestion_queue_url" {
  description = "SQS queue URL for ingestion events"
  value       = aws_sqs_queue.events.url
}

output "ingestion_queue_arn" {
  description = "SQS queue ARN for ingestion events"
  value       = aws_sqs_queue.events.arn
}

output "ingestion_dlq_url" {
  description = "SQS Dead-Letter Queue URL for failed ingestion messages"
  value       = aws_sqs_queue.dlq.url
}

output "ingestion_dlq_arn" {
  description = "SQS Dead-Letter Queue ARN"
  value       = aws_sqs_queue.dlq.arn
}

output "ecs_cluster_arn" {
  description = "ECS cluster ARN (reusable by retrieval/generation services if desired)"
  value       = aws_ecs_cluster.ingestion.arn
}

output "worker_task_role_arn" {
  description = "IAM role ARN assumed by the ingestion worker task"
  value       = aws_iam_role.worker_task.arn
}

output "worker_security_group_id" {
  description = "Security group ID of the ingestion worker (useful for DB ingress rules)"
  value       = aws_security_group.worker.id
}
