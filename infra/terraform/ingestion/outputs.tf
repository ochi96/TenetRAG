resource "aws_ssm_parameter" "ingestion_queue_url" {
  name  = "${var.ssm_prefix}/ingestion/queue_url"
  type  = "String"
  value = aws_sqs_queue.ingestion.url
  tags  = local.common_tags
}

resource "aws_ssm_parameter" "ingestion_bucket" {
  name  = "${var.ssm_prefix}/ingestion/bucket"
  type  = "String"
  value = local.doc_uploads_bucket_name
  tags  = local.common_tags
}

output "ecs_cluster_name" {
  description = "Name of the ECS cluster running the ingestion worker."
  value       = local.ecs_cluster_name
  sensitive   = true
}

output "ecs_service_name" {
  description = "Name of the ECS service for the ingestion worker."
  value       = aws_ecs_service.worker.name
}

output "worker_task_family" {
  description = "Task definition family name for the ingestion worker."
  value       = aws_ecs_task_definition.worker.family
}

output "ingestion_queue_url" {
  description = "URL of the main SQS ingestion queue."
  value       = aws_sqs_queue.ingestion.url
}

output "ingestion_dlq_url" {
  description = "URL of the SQS Dead-Letter Queue."
  value       = aws_sqs_queue.dlq.url
}

output "worker_task_role_arn" {
  description = "IAM task role ARN assumed by worker.py at runtime."
  value       = aws_iam_role.task.arn
}
