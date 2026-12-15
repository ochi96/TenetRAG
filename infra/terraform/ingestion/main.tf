locals {
  name_prefix = "${var.project_name}-${var.environment}-ingestion"
  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Component   = "ingestion"
      ManagedBy   = "terraform"
    },
    var.tags
  )
}

data "aws_caller_identity" "current" {}

# --- S3 Bucket for Raw Uploaded Documents ---
resource "aws_s3_bucket" "docs" {
  bucket = "${local.name_prefix}-docs-${data.aws_caller_identity.current.account_id}"
  tags   = local.common_tags
}

resource "aws_s3_bucket_versioning" "docs" {
  bucket = aws_s3_bucket.docs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "docs" {
  bucket = aws_s3_bucket.docs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "docs" {
  bucket = aws_s3_bucket.docs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# --- SQS Dead-Letter Queue & Main Ingestion Queue ---
resource "aws_sqs_queue" "dlq" {
  name                      = "${local.name_prefix}-dlq"
  message_retention_seconds = 1209600 # 14 days
  tags                      = local.common_tags
}

resource "aws_sqs_queue" "events" {
  name                       = "${local.name_prefix}-queue"
  visibility_timeout_seconds = var.sqs_visibility_timeout_seconds
  message_retention_seconds  = 345600 # 4 days
  receive_wait_time_seconds  = 20

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.dlq_max_receive_count
  })

  tags = local.common_tags
}

data "aws_iam_policy_document" "sqs_s3_publish" {
  statement {
    sid     = "AllowS3IngestionEvents"
    effect  = "Allow"
    actions = ["sqs:SendMessage"]

    principals {
      type        = "Service"
      identifiers = ["s3.amazonaws.com"]
    }

    resources = [aws_sqs_queue.events.arn]

    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_s3_bucket.docs.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_sqs_queue_policy" "events" {
  queue_url = aws_sqs_queue.events.id
  policy    = data.aws_iam_policy_document.sqs_s3_publish.json
}

resource "aws_s3_bucket_notification" "docs_uploaded" {
  bucket = aws_s3_bucket.docs.id

  queue {
    queue_arn     = aws_sqs_queue.events.arn
    events        = ["s3:ObjectCreated:*"]
    filter_prefix = var.s3_raw_prefix
  }

  depends_on = [aws_sqs_queue_policy.events]
}

# --- CloudWatch Log Group & Security Group ---
resource "aws_cloudwatch_log_group" "worker" {
  name              = "/ecs/${local.name_prefix}-worker"
  retention_in_days = 30
  tags              = local.common_tags
}

resource "aws_security_group" "worker" {
  name        = "${local.name_prefix}-worker-sg"
  description = "Egress-only security group for ingestion worker tasks"
  vpc_id      = var.vpc_id
  tags        = local.common_tags
}

resource "aws_vpc_security_group_egress_rule" "worker_all_outbound" {
  security_group_id = aws_security_group.worker.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Allow outbound traffic to AWS endpoints, DB, and model APIs"
}

# --- IAM Roles for ECS Fargate Execution & Worker Task ---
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
  name               = "${local.name_prefix}-exec-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_assume.json
  tags               = local.common_tags
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role" "worker_task" {
  name               = "${local.name_prefix}-task-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_assume.json
  tags               = local.common_tags
}

data "aws_iam_policy_document" "worker_permissions" {
  statement {
    sid    = "ReadUploadedDocuments"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:HeadObject"
    ]
    resources = ["${aws_s3_bucket.docs.arn}/*"]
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
    resources = [aws_sqs_queue.events.arn]
  }

  dynamic "statement" {
    for_each = var.db_secret_arn != "" ? [1] : []
    content {
      sid       = "ReadDbSecret"
      effect    = "Allow"
      actions   = ["secretsmanager:GetSecretValue"]
      resources = [var.db_secret_arn]
    }
  }
}

resource "aws_iam_role_policy" "worker_permissions" {
  name   = "${local.name_prefix}-worker-policy"
  role   = aws_iam_role.worker_task.id
  policy = data.aws_iam_policy_document.worker_permissions.json
}

# --- ECS Cluster, Task Definition & Service ---
resource "aws_ecs_cluster" "ingestion" {
  name = "${local.name_prefix}-cluster"
  tags = local.common_tags
}

locals {
  base_env = [
    { name = "AWS_REGION", value = var.aws_region },
    { name = "INGESTION_S3_BUCKET", value = aws_s3_bucket.docs.bucket },
    { name = "INGESTION_S3_PREFIX", value = var.s3_raw_prefix },
    { name = "INGESTION_SQS_QUEUE_URL", value = aws_sqs_queue.events.url },
    { name = "INGESTION_DLQ_URL", value = aws_sqs_queue.dlq.url }
  ]

  extra_env = [
    for k, v in var.app_env_vars : {
      name  = k
      value = v
    }
  ]
}

resource "aws_ecs_task_definition" "worker" {
  family                   = "${local.name_prefix}-worker"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = tostring(var.worker_cpu)
  memory                   = tostring(var.worker_memory)
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.worker_task.arn

  container_definitions = jsonencode([
    {
      name        = "ingestion-worker"
      image       = var.ingestion_worker_image
      essential   = true
      environment = concat(local.base_env, local.extra_env)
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
  name            = "${local.name_prefix}-worker"
  cluster         = aws_ecs_cluster.ingestion.id
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = var.worker_desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.worker.id]
    assign_public_ip = false
  }

  tags = local.common_tags
}
