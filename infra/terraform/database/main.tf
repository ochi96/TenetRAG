locals {
  name_prefix = "${var.project_name}-${var.environment}-db"
  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Layer       = "database"
      ManagedBy   = "terraform"
    },
    var.tags
  )
}

# --- Read Layer 1 (Networking) State From S3 ---
data "terraform_remote_state" "networking" {
  backend = "s3"

  config = {
    bucket = var.networking_state_bucket
    key    = var.networking_state_key
    region = var.networking_state_region
  }
}

locals {
  vpc_id                     = data.terraform_remote_state.networking.outputs.vpc_id
  database_subnet_ids        = data.terraform_remote_state.networking.outputs.database_subnet_ids
  private_subnet_ids         = data.terraform_remote_state.networking.outputs.private_subnet_ids
  database_security_group_id = data.terraform_remote_state.networking.outputs.database_security_group_id
  workload_security_group_id = data.terraform_remote_state.networking.outputs.workload_security_group_id
}

# --- Security Group Rules (Attached to Layer 1 Base Security Group) ---
resource "aws_vpc_security_group_ingress_rule" "workload_to_db" {
  security_group_id            = local.database_security_group_id
  referenced_security_group_id = local.workload_security_group_id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Allow PostgreSQL access from private workload containers"
}

resource "aws_vpc_security_group_ingress_rule" "proxy_to_aurora" {
  security_group_id            = local.database_security_group_id
  referenced_security_group_id = local.database_security_group_id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Allow RDS Proxy inside database SG to reach Aurora instances"
}

resource "aws_vpc_security_group_egress_rule" "db_to_db_sg" {
  security_group_id            = local.database_security_group_id
  referenced_security_group_id = local.database_security_group_id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Allow RDS Proxy outbound connections to Aurora cluster"
}

# --- DB Subnet Group & Parameter Group ---
resource "aws_db_subnet_group" "main" {
  name        = "${local.name_prefix}-subnet-group"
  description = "Isolated database subnets for TenetRAG Aurora PostgreSQL"
  subnet_ids  = local.database_subnet_ids

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-subnet-group"
  })
}

resource "aws_rds_cluster_parameter_group" "pgvector" {
  name        = "${local.name_prefix}-pg16-params"
  family      = "aurora-postgresql16"
  description = "Aurora PostgreSQL 16 parameter group for TenetRAG pgvector workloads"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  tags = local.common_tags
}

# --- Credentials in AWS Secrets Manager ---
resource "random_password" "master" {
  length           = 28
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_secretsmanager_secret" "db_credentials" {
  name_prefix             = "${local.name_prefix}-credentials-"
  description             = "Database connection credentials for TenetRAG PostgreSQL"
  recovery_window_in_days = 7
  tags                    = local.common_tags
}

resource "aws_secretsmanager_secret_version" "db_credentials" {
  secret_id = aws_secretsmanager_secret.db_credentials.id
  secret_string = jsonencode({
    engine   = "postgres"
    username = var.master_username
    password = random_password.master.result
    host     = aws_rds_cluster.main.endpoint
    port     = 5432
    dbname   = var.database_name
  })
}

# --- Aurora PostgreSQL Cluster (Serverless v2) ---
resource "aws_rds_cluster" "main" {
  cluster_identifier              = "${local.name_prefix}-cluster"
  engine                          = "aurora-postgresql"
  engine_mode                     = "provisioned"
  engine_version                  = var.engine_version
  database_name                   = var.database_name
  master_username                 = var.master_username
  master_password                 = random_password.master.result
  db_subnet_group_name            = aws_db_subnet_group.main.name
  vpc_security_group_ids          = [local.database_security_group_id]
  db_cluster_parameter_group_name = aws_rds_cluster_parameter_group.pgvector.name
  storage_encrypted               = true
  backup_retention_period         = var.backup_retention_days
  deletion_protection             = var.deletion_protection
  skip_final_snapshot             = var.skip_final_snapshot
  final_snapshot_identifier       = var.skip_final_snapshot ? null : "${local.name_prefix}-final-snapshot"
  enabled_cloudwatch_logs_exports = ["postgresql"]

  serverlessv2_scaling_configuration {
    min_capacity = var.serverless_min_capacity
    max_capacity = var.serverless_max_capacity
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-cluster"
  })
}

resource "aws_rds_cluster_instance" "writer" {
  identifier          = "${local.name_prefix}-writer"
  cluster_identifier  = aws_rds_cluster.main.id
  instance_class      = "db.serverless"
  engine              = aws_rds_cluster.main.engine
  engine_version      = aws_rds_cluster.main.engine_version
  publicly_accessible = false

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-writer"
    Role = "writer"
  })
}

resource "aws_rds_cluster_instance" "readers" {
  count               = var.reader_count
  identifier          = "${local.name_prefix}-reader-${count.index}"
  cluster_identifier  = aws_rds_cluster.main.id
  instance_class      = "db.serverless"
  engine              = aws_rds_cluster.main.engine
  engine_version      = aws_rds_cluster.main.engine_version
  publicly_accessible = false

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-reader-${count.index}"
    Role = "reader"
  })

  depends_on = [aws_rds_cluster_instance.writer]
}

# --- Optional Amazon RDS Proxy for Connection Pooling ---
data "aws_iam_policy_document" "rds_proxy_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "rds_proxy" {
  count              = var.enable_rds_proxy ? 1 : 0
  name               = "${local.name_prefix}-rds-proxy-role"
  assume_role_policy = data.aws_iam_policy_document.rds_proxy_assume.json
  tags               = local.common_tags
}

data "aws_iam_policy_document" "rds_proxy_secret" {
  count = var.enable_rds_proxy ? 1 : 0

  statement {
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.db_credentials.arn]
  }
}

resource "aws_iam_role_policy" "rds_proxy_secret" {
  count  = var.enable_rds_proxy ? 1 : 0
  name   = "${local.name_prefix}-rds-proxy-secret-policy"
  role   = aws_iam_role.rds_proxy[0].id
  policy = data.aws_iam_policy_document.rds_proxy_secret[0].json
}

resource "aws_db_proxy" "main" {
  count                  = var.enable_rds_proxy ? 1 : 0
  name                   = "${local.name_prefix}-proxy"
  debug_logging          = false
  engine_family          = "POSTGRESQL"
  idle_client_timeout    = 1800
  require_tls            = true
  role_arn               = aws_iam_role.rds_proxy[0].arn
  vpc_security_group_ids = [local.database_security_group_id]
  vpc_subnet_ids         = local.private_subnet_ids

  auth {
    auth_scheme = "SECRETS"
    description = "Aurora master credentials in Secrets Manager"
    iam_auth    = "DISABLED"
    secret_arn  = aws_secretsmanager_secret.db_credentials.arn
  }

  tags = local.common_tags

  depends_on = [aws_secretsmanager_secret_version.db_credentials]
}

resource "aws_db_proxy_default_target_group" "main" {
  count         = var.enable_rds_proxy ? 1 : 0
  db_proxy_name = aws_db_proxy.main[0].name

  connection_pool_config {
    connection_borrow_timeout    = 120
    max_connections_percent      = 90
    max_idle_connections_percent = 50
  }

  lifecycle {
    replace_triggered_by = [aws_db_proxy.main[0].id]
  }
}

resource "aws_db_proxy_target" "aurora" {
  count                 = var.enable_rds_proxy ? 1 : 0
  db_proxy_name         = aws_db_proxy.main[0].name
  target_group_name     = aws_db_proxy_default_target_group.main[0].name
  db_cluster_identifier = aws_rds_cluster.main.id
}
