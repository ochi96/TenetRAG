output "ingestion_bucket_name" {
  description = "S3 bucket name where raw documents are uploaded for ingestion"
  value       = aws_s3_bucket.documents.bucket
}

output "ingestion_bucket_arn" {
  description = "ARN of the raw document S3 bucket"
  value       = aws_s3_bucket.documents.arn
}

output "ingestion_queue_url" {
  description = "SQS queue URL consumed by ingestion workers"
  value       = aws_sqs_queue.ingestion.url
}

output "ingestion_queue_arn" {
  description = "SQS queue ARN consumed by ingestion workers"
  value       = aws_sqs_queue.ingestion.arn
}

output "ingestion_dlq_url" {
  description = "SQS Dead-Letter Queue URL for failed ingestion messages"
  value       = aws_sqs_queue.dlq.url
}

output "ecs_cluster_name" {
  description = "ECS cluster name hosting the ingestion worker service"
  value       = aws_ecs_cluster.main.name
}

output "ecs_service_name" {
  description = "ECS Fargate Spot service name for the ingestion worker"
  value       = aws_ecs_service.worker.name
}

output "worker_task_role_arn" {
  description = "IAM Task Role ARN for the ingestion worker"
  value       = aws_iam_role.task.arn
}


output "worker_task_family" {
  description = "Task definition family name for the ingestion worker"
  value       = aws_ecs_task_definition.worker.family
}
