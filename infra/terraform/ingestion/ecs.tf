resource "aws_security_group" "worker" {
  name        = "${local.name_prefix}-worker-sg"
  description = "ECS Fargate ingestion worker; no inbound ports"
  vpc_id      = local.vpc_id

  egress {
    description = "Outbound HTTPS for AWS APIs and TCP 5432 to RDS"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-worker-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "db_from_worker" {
  security_group_id            = local.db_security_group_id
  referenced_security_group_id = aws_security_group.worker.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "PostgreSQL from ECS ingestion worker"
}

resource "aws_cloudwatch_log_group" "worker" {
  name              = "/ecs/${local.name_prefix}-ingestion-worker"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}

resource "aws_ecs_cluster" "ingestion" {
  name = "${local.name_prefix}-ingestion-cluster"
  tags = local.common_tags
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
  cluster         = aws_ecs_cluster.ingestion.id
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = local.target_subnet_ids
    security_groups  = [aws_security_group.worker.id]
    assign_public_ip = var.assign_public_ip
  }

  tags = local.common_tags
}
