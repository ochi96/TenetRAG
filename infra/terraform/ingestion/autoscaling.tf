# resource "aws_appautoscaling_target" "worker" {
#   service_namespace  = "ecs"
#   scalable_dimension = "ecs:service:DesiredCount"
#   resource_id        = "service/${aws_ecs_cluster.ingestion.name}/${aws_ecs_service.worker.name}"
#   min_capacity       = 0
#   max_capacity       = var.max_worker_tasks
# }

# # Step 1: Queue-depth target tracking (with FILL guard for 0-task datapoints)
# resource "aws_appautoscaling_policy" "worker_queue_target" {
#   name               = "${local.name_prefix}-worker-queue-target"
#   policy_type        = "TargetTrackingScaling"
#   resource_id        = aws_appautoscaling_target.worker.resource_id
#   scalable_dimension = aws_appautoscaling_target.worker.scalable_dimension
#   service_namespace  = aws_appautoscaling_target.worker.service_namespace

#   target_tracking_scaling_policy_configuration {
#     target_value       = var.messages_per_task_target # e.g. 8
#     scale_in_cooldown  = 300
#     scale_out_cooldown = 120

#     customized_metric_specification {
#       metrics {
#         id          = "backlog"
#         return_data = false
#         metric_stat {
#           metric {
#             namespace   = "AWS/SQS"
#             metric_name = "ApproximateNumberOfMessagesVisible"
#             dimensions {
#               name  = "QueueName"
#               value = aws_sqs_queue.ingestion.name
#             }
#           }
#           stat = "Average"
#         }
#       }

#       metrics {
#         id          = "running"
#         return_data = false
#         metric_stat {
#           metric {
#             namespace   = "ECS/ContainerInsights"
#             metric_name = "RunningTaskCount"
#             dimensions {
#               name  = "ClusterName"
#               value = aws_ecs_cluster.ingestion.name
#             }
#             dimensions {
#               name  = "ServiceName"
#               value = aws_ecs_service.worker.name
#             }
#           }
#           stat = "Average"
#         }
#       }

#       metrics {
#         id          = "backlog_per_task"
#         expression  = "IF(FILL(running, 0) > 0, backlog / FILL(running, 0), backlog)"
#         return_data = true
#       }
#     }
#   }
# }
