output "alb_dns_name" {
  value       = aws_lb.rag.dns_name
  description = "DNS name of the public serving ALB."
}

output "endpoint_url" {
  value       = "http://${aws_lb.rag.dns_name}"
  description = "Base HTTP URL for the RAG API."
}

output "ecs_cluster_name" {
  value       = local.ecs_cluster_name
  description = "ECS cluster name for the serving stack."
  sensitive   = true
}

output "ecs_service_name" {
  value       = aws_ecs_service.rag.name
  description = "ECS service name for the serving stack."
}

output "task_role_arn" {
  value       = aws_iam_role.task.arn
  description = "IAM task role ARN for the RAG API container."
}

