locals {
  rag_ssm_params = {
    "rag/ecs_cluster_name"   = local.ecs_cluster_name
    "rag/ecs_service_name"   = aws_ecs_service.rag.name
    "rag/task_family"        = aws_ecs_task_definition.rag.family
    "rag/task_role_arn"      = aws_iam_role.task.arn
    "rag/execution_role_arn" = aws_iam_role.execution.arn
    "rag/log_group_name"     = aws_cloudwatch_log_group.rag.name
  }
}

resource "aws_ssm_parameter" "rag" {
  for_each = local.rag_ssm_params

  name      = "${var.ssm_prefix}/${each.key}"
  type      = "String"
  value     = each.value
  overwrite = true
  tags      = local.common_tags
}
