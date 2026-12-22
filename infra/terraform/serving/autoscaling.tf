resource "aws_appautoscaling_target" "rag" {
  service_namespace  = "ecs"
  scalable_dimension = "ecs:service:DesiredCount"
  resource_id        = "service/${local.ecs_cluster_name}/${aws_ecs_service.rag.name}"
  min_capacity       = var.min_capacity
  max_capacity       = var.max_capacity
}

resource "aws_appautoscaling_policy" "rag_alb_requests" {
  name               = "${var.name}-alb-req-target"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.rag.service_namespace
  scalable_dimension = aws_appautoscaling_target.rag.scalable_dimension
  resource_id        = aws_appautoscaling_target.rag.resource_id

  target_tracking_scaling_policy_configuration {
    target_value       = var.alb_requests_target_value
    scale_in_cooldown  = var.scale_in_cooldown_seconds
    scale_out_cooldown = var.scale_out_cooldown_seconds

    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.rag.arn_suffix}/${aws_lb_target_group.rag.arn_suffix}"
    }
  }
}
