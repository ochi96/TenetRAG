locals {
  serving_ssm_params = {
    "serving/endpoint_url"       = "http://${aws_lb.rag.dns_name}"
    "serving/alb_dns_name"       = aws_lb.rag.dns_name
    "serving/alb_arn"            = aws_lb.rag.arn
    "serving/target_group_arn"   = aws_lb_target_group.rag.arn
    "serving/ecs_cluster_name"   = local.ecs_cluster_name
    "serving/ecs_service_name"   = aws_ecs_service.rag.name
    "serving/task_family"        = aws_ecs_task_definition.rag.family
    "serving/task_role_arn"      = aws_iam_role.task.arn
    "serving/execution_role_arn" = aws_iam_role.execution.arn
    "serving/task_sg_id"         = aws_security_group.task.id
    "serving/alb_sg_id"          = aws_security_group.alb.id
    "serving/log_group_name"     = aws_cloudwatch_log_group.rag.name
  }
}

resource "aws_ssm_parameter" "serving" {
  for_each = local.serving_ssm_params

  name  = "${var.ssm_prefix}/${each.key}"
  type  = "String"
  value = each.value
  tags  = local.common_tags
}
