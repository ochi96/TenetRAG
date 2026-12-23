resource "aws_cloudwatch_log_group" "worker" {
  name              = "/ecs/${local.name_prefix}-ingestion-worker"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}


resource "aws_ecs_task_definition" "worker" {
  family                   = "${local.name_prefix}-ingestion-worker"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = tostring(var.worker_cpu)
  memory                   = tostring(var.worker_memory)
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "worker"
      image     = local.worker_image_uri
      essential = true

      environment = [
        { name = "AWS_REGION", value = var.aws_region },
        { name = "SSM_PARAM_PREFIX", value = var.ssm_prefix },
        { name = "DB_SECRET_ID", value = local.db_secret_arn },
        { name = "DB_SSLMODE", value = "require" },
        { name = "EMBEDDING_PROVIDER", value = var.embedding_provider },
        { name = "LOG_LEVEL", value = var.log_level }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.worker.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "worker"
        }
      }
    }
  ])

  tags = local.common_tags
}

resource "aws_ecs_service" "worker" {
  name            = "${local.name_prefix}-ingestion-worker"
  cluster         = local.ecs_cluster_name
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets         = local.target_subnet_ids
    security_groups = [local.ingestion_security_group_id]
  }

  tags = local.common_tags
}
