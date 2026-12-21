locals {
  ingestion_ssm_params = {
    "ingestion/queue_url"          = aws_sqs_queue.ingestion.url
    "ingestion/queue_arn"          = aws_sqs_queue.ingestion.arn
    "ingestion/dlq_url"            = aws_sqs_queue.dlq.url
    "ingestion/dlq_arn"            = aws_sqs_queue.dlq.arn
    "ingestion/ecs_cluster_name"   = aws_ecs_cluster.ingestion.name
    "ingestion/ecs_service_name"   = aws_ecs_service.worker.name
    "ingestion/task_family"        = aws_ecs_task_definition.worker.family
    "ingestion/task_role_arn"      = aws_iam_role.task.arn
    "ingestion/execution_role_arn" = aws_iam_role.execution.arn
    "ingestion/worker_sg_id"       = aws_security_group.worker.id
  }
}

resource "aws_ssm_parameter" "ingestion" {
  for_each = local.ingestion_ssm_params

  name      = "${var.ssm_prefix}/${each.key}"
  type      = "String"
  value     = each.value
  tags      = local.common_tags
  overwrite = true
}
