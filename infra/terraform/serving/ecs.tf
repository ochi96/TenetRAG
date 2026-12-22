resource "aws_cloudwatch_log_group" "rag" {
  name              = "/ecs/${var.name}"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}


resource "aws_ecs_task_definition" "rag" {
  family                   = var.name
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "api"
      image     = local.image_uri
      essential = true
      portMappings = [
        {
          containerPort = var.container_port
          hostPort      = var.container_port
          protocol      = "tcp"
        }
      ]
      environment = [
        { name = "AWS_REGION", value = var.aws_region },
        { name = "SSM_PREFIX", value = var.ssm_prefix }
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.rag.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "api"
        }
      }
    }
  ])

  tags = local.common_tags
}

resource "aws_ecs_service" "rag" {
  name            = "${var.name}-svc"
  cluster         = local.ecs_cluster_name
  task_definition = aws_ecs_task_definition.rag.arn
  desired_count   = var.min_capacity
  launch_type     = "FARGATE"
  #   stop_timeout    = var.stop_timeout_seconds

  network_configuration {
    subnets          = local.public_subnets
    security_groups  = [aws_security_group.task.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.rag.arn
    container_name   = "api"
    container_port   = var.container_port
  }

  tags = local.common_tags

  depends_on = [aws_lb_listener.http]
}
