resource "aws_cloudwatch_log_group" "rag" {
  name              = "/ecs/${local.name_prefix}-rag"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}

resource "aws_ecs_task_definition" "rag" {
  family                   = "${local.name_prefix}-rag"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = tostring(var.task_cpu)
  memory                   = tostring(var.task_memory)
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "rag"
      image     = local.rag_image_uri
      essential = true
      portMappings = [
        {
          containerPort = var.rag_port
          protocol      = "tcp"
        }
      ]
      environment = [
        { name = "DB_HOST", value = trimspace(data.aws_ssm_parameter.db_host.value) },
        { name = "DB_PORT", value = trimspace(data.aws_ssm_parameter.db_port.value) },
        { name = "DB_NAME", value = trimspace(data.aws_ssm_parameter.db_name.value) },
        { name = "AWS_REGION", value = var.aws_region }
      ]
      secrets = [
        { name = "DB_USER", valueFrom = "${local.db_secret_arn}:username::" },
        { name = "DB_PASSWORD", valueFrom = "${local.db_secret_arn}:password::" }
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.rag.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "rag"
        }
      }
    }
  ])

  tags = local.common_tags
}

resource "aws_ecs_service" "rag" {
  name                              = "${local.name_prefix}-rag-service"
  cluster                           = local.ecs_cluster_name
  task_definition                   = aws_ecs_task_definition.rag.arn
  desired_count                     = var.desired_count
  launch_type                       = "FARGATE"
  health_check_grace_period_seconds = 60

  network_configuration {
    subnets          = local.private_workload_subnet_ids
    security_groups  = [local.rag_sg_id]
    assign_public_ip = false
  }

  #   load_balancer {
  #     target_group_arn = local.target_group_arn
  #     container_name   = "rag"
  #     container_port   = var.rag_port
  #   }

  tags = local.common_tags
}

