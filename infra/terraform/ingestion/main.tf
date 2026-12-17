data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.project_name}-${var.environment}-ing"
  bucket_name = "${var.project_name}-${var.environment}-ingest-${data.aws_caller_identity.current.account_id}"
  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Layer       = "ingestion"
      ManagedBy   = "terraform"
    },
    var.tags
  )
}

# --- Layer 1 (Networking) & Layer 2 (Database) Remote State ---
data "terraform_remote_state" "networking" {
  backend = "s3"

  config = {
    bucket = var.networking_state_bucket
    key    = var.networking_state_key
    region = var.networking_state_region
  }
}

data "terraform_remote_state" "database" {
  backend = "s3"

  config = {
    bucket = var.database_state_bucket
    key    = var.database_state_key
    region = var.database_state_region
  }
}

data "terraform_remote_state" "bootstrap" {
  backend = "s3"
  config = {
    bucket = var.bootstrap_state_bucket
    key    = var.bootstrap_state_key
    region = var.bootstrap_state_region
  }
}



locals {
  worker_repo_url = data.terraform_remote_state.bootstrap.outputs.ecr_repository_urls["worker"]
  worker_image    = "${local.worker_repo_url}:${var.worker_image_tag}"
}

locals {
  private_subnet_ids         = data.terraform_remote_state.networking.outputs.private_subnet_ids
  workload_security_group_id = data.terraform_remote_state.networking.outputs.workload_security_group_id
  db_proxy_endpoint          = data.terraform_remote_state.database.outputs.db_proxy_endpoint
  db_port                    = data.terraform_remote_state.database.outputs.db_port
  db_name                    = data.terraform_remote_state.database.outputs.db_name
  db_secret_arn              = data.terraform_remote_state.database.outputs.db_secret_arn
}

# --- S3 Source Bucket for Raw Documents ---
resource "aws_s3_bucket" "documents" {
  bucket = local.bucket_name
  tags   = merge(local.common_tags, { Name = local.bucket_name })
}

resource "aws_s3_bucket_versioning" "documents" {
  bucket = aws_s3_bucket.documents.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "documents" {
  bucket = aws_s3_bucket.documents.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "documents" {
  bucket = aws_s3_bucket.documents.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# --- SQS Dead-Letter Queue & Main Ingestion Queue ---
resource "aws_sqs_queue" "dlq" {
  name                      = "${local.name_prefix}-dlq"
  message_retention_seconds = 1209600 # 14 days
  sqs_managed_sse_enabled   = true
  tags                      = merge(local.common_tags, { Name = "${local.name_prefix}-dlq" })
}

resource "aws_sqs_queue" "ingestion" {
  name                       = "${local.name_prefix}-queue"
  visibility_timeout_seconds = var.sqs_visibility_timeout_seconds
  message_retention_seconds  = 345600 # 4 days
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.sqs_max_receive_count
  })

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-queue" })
}

data "aws_iam_policy_document" "sqs_from_s3" {
  statement {
    sid     = "AllowS3SendMessage"
    effect  = "Allow"
    actions = ["sqs:SendMessage"]

    principals {
      type        = "Service"
      identifiers = ["s3.amazonaws.com"]
    }

    resources = [aws_sqs_queue.ingestion.arn]

    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_s3_bucket.documents.arn]
    }
  }
}

resource "aws_sqs_queue_policy" "ingestion" {
  queue_url = aws_sqs_queue.ingestion.id
  policy    = data.aws_iam_policy_document.sqs_from_s3.json
}

resource "aws_s3_bucket_notification" "on_upload" {
  bucket = aws_s3_bucket.documents.id

  queue {
    queue_arn     = aws_sqs_queue.ingestion.arn
    events        = ["s3:ObjectCreated:*"]
    filter_prefix = var.s3_event_filter_prefix
  }

  depends_on = [aws_sqs_queue_policy.ingestion]
}

# --- CloudWatch Log Group & ECS Cluster (FARGATE_SPOT) ---
resource "aws_cloudwatch_log_group" "worker" {
  name              = "/ecs/${local.name_prefix}-worker"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}

resource "aws_ecs_cluster" "main" {
  name = "${local.name_prefix}-cluster"
  tags = local.common_tags
}

resource "aws_ecs_cluster_capacity_providers" "main" {
  cluster_name       = aws_ecs_cluster.main.name
  capacity_providers = ["FARGATE_SPOT", "FARGATE"]

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE_SPOT"
    weight            = 1
  }
}

# --- IAM Execution Role & Task Role ---
data "aws_iam_policy_document" "ecs_task_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name               = "${local.name_prefix}-ecs-exec-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_assume.json
  tags               = local.common_tags
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_secrets" {
  statement {
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.db_secret_arn]
  }
}

resource "aws_iam_role_policy" "execution_secrets" {
  name   = "${local.name_prefix}-exec-db-secret"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_secrets.json
}

resource "aws_iam_role" "task" {
  name               = "${local.name_prefix}-ecs-task-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_assume.json
  tags               = local.common_tags
}

data "aws_iam_policy_document" "worker_permissions" {
  statement {
    sid    = "ReadSourceDocuments"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:ListBucket"
    ]
    resources = [
      aws_s3_bucket.documents.arn,
      "${aws_s3_bucket.documents.arn}/*"
    ]
  }

  statement {
    sid    = "ConsumeIngestionQueue"
    effect = "Allow"
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:ChangeMessageVisibility",
      "sqs:GetQueueAttributes"
    ]
    resources = [aws_sqs_queue.ingestion.arn]
  }

  statement {
    sid    = "ReadDatabaseCredentials"
    effect = "Allow"
    actions = [
      "secretsmanager:GetSecretValue"
    ]
    resources = [local.db_secret_arn]
  }
}

resource "aws_iam_role_policy" "worker_permissions" {
  name   = "${local.name_prefix}-worker-policy"
  role   = aws_iam_role.task.id
  policy = data.aws_iam_policy_document.worker_permissions.json
}

# --- ECS Task Definition & Fargate Spot Service ---
resource "aws_ecs_task_definition" "worker" {
  family                   = "${local.name_prefix}-worker"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.worker_cpu)
  memory                   = tostring(var.worker_memory)
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "ingestion-worker"
      image     = local.worker_image
      essential = true

      environment = [
        { name = "AWS_REGION", value = var.aws_region },
        { name = "INGESTION_BUCKET", value = aws_s3_bucket.documents.bucket },
        { name = "INGESTION_QUEUE_URL", value = aws_sqs_queue.ingestion.url },
        { name = "INGESTION_DLQ_URL", value = aws_sqs_queue.dlq.url },
        { name = "DB_HOST", value = local.db_proxy_endpoint },
        { name = "DB_PORT", value = tostring(local.db_port) },
        { name = "DB_NAME", value = local.db_name }
      ]

      secrets = [
        {
          name      = "DB_CREDENTIALS_SECRET_JSON"
          valueFrom = local.db_secret_arn
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.worker.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "worker"
        }
      }
    }
  ])

  tags = local.common_tags
}

resource "aws_ecs_service" "worker" {
  name            = "${local.name_prefix}-service"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = var.min_worker_tasks

  capacity_provider_strategy {
    capacity_provider = "FARGATE_SPOT"
    base              = 0
    weight            = 1
  }

  network_configuration {
    subnets          = local.private_subnet_ids
    security_groups  = [local.workload_security_group_id]
    assign_public_ip = false
  }

  lifecycle {
    ignore_changes = [desired_count, task_definition]
  }

  tags = local.common_tags

  depends_on = [aws_ecs_cluster_capacity_providers.main]
}

# --- Application Auto Scaling (Scale 0 -> N on Queue Depth, Scale -> 0 When Empty) ---
# --- Application Auto Scaling Target (Scale-to-Zero) ---
resource "aws_appautoscaling_target" "worker" {
  max_capacity       = var.max_worker_tasks
  min_capacity       = var.min_worker_tasks
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.worker.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

# --- Scale-Out Policy (Add capacity when SQS has messages) ---
resource "aws_appautoscaling_policy" "worker_scale_out" {
  name               = "${local.name_prefix}-scale-out"
  policy_type        = "StepScaling"
  resource_id        = aws_appautoscaling_target.worker.resource_id
  scalable_dimension = aws_appautoscaling_target.worker.scalable_dimension
  service_namespace  = aws_appautoscaling_target.worker.service_namespace

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 60
    metric_aggregation_type = "Maximum"

    step_adjustment {
      metric_interval_lower_bound = 0
      scaling_adjustment          = 1
    }
  }
}

# --- Scale-In Policy (Drain back to 0 when SQS is empty) ---
resource "aws_appautoscaling_policy" "worker_scale_in" {
  name               = "${local.name_prefix}-scale-in"
  policy_type        = "StepScaling"
  resource_id        = aws_appautoscaling_target.worker.resource_id
  scalable_dimension = aws_appautoscaling_target.worker.scalable_dimension
  service_namespace  = aws_appautoscaling_target.worker.service_namespace

  step_scaling_policy_configuration {
    adjustment_type         = "ExactCapacity"
    cooldown                = 120
    metric_aggregation_type = "Maximum"

    step_adjustment {
      metric_interval_upper_bound = 0
      scaling_adjustment          = 0
    }
  }
}

# --- CloudWatch Alarm: Scale Out on Queue Depth ---
resource "aws_cloudwatch_metric_alarm" "queue_depth_high" {
  alarm_name          = "${local.name_prefix}-queue-depth-high"
  alarm_description   = "Scale out ingestion worker when SQS queue has visible messages"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Maximum"
  threshold           = var.queue_scale_out_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    QueueName = aws_sqs_queue.ingestion.name
  }

  alarm_actions = [aws_appautoscaling_policy.worker_scale_out.arn]
  tags          = local.common_tags
}

# --- CloudWatch Alarm: Scale In to Zero When Queue Is Empty ---
resource "aws_cloudwatch_metric_alarm" "queue_depth_empty" {
  alarm_name          = "${local.name_prefix}-queue-depth-empty"
  alarm_description   = "Scale ingestion worker back to zero when SQS queue stays empty"
  comparison_operator = "LessThanOrEqualToThreshold"
  evaluation_periods  = 3
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Maximum"
  threshold           = 0
  treat_missing_data  = "notBreaching"

  dimensions = {
    QueueName = aws_sqs_queue.ingestion.name
  }

  alarm_actions = [aws_appautoscaling_policy.worker_scale_in.arn]
  tags          = local.common_tags
}

# --- DLQ Alarm (Visibility Into Poison / Repeatedly Failing Messages) ---
resource "aws_cloudwatch_metric_alarm" "dlq_messages_present" {
  alarm_name          = "${local.name_prefix}-dlq-messages"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Alert when ingestion messages land in the Dead-Letter Queue"
  treat_missing_data  = "notBreaching"

  dimensions = {
    QueueName = aws_sqs_queue.dlq.name
  }

  tags = local.common_tags
}
