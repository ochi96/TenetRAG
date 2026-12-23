resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Public ALB ingress"
  vpc_id      = aws_vpc.main.id
  tags        = merge(local.common_tags, { Name = "${local.name_prefix}-alb-sg" })
}

resource "aws_security_group" "serving" {
  name        = "${local.name_prefix}-serving-sg"
  description = "ECS Fargate serving API tasks"
  vpc_id      = aws_vpc.main.id
  tags        = merge(local.common_tags, { Name = "${local.name_prefix}-serving-sg" })
}

resource "aws_security_group" "ingestion" {
  name        = "${local.name_prefix}-ingestion-sg"
  description = "ECS Fargate ingestion worker tasks"
  vpc_id      = aws_vpc.main.id
  tags        = merge(local.common_tags, { Name = "${local.name_prefix}-ingestion-sg" })
}

resource "aws_security_group" "db" {
  name        = "${local.name_prefix}-db-sg"
  description = "PostgreSQL RDS / Proxy (private_db)"
  vpc_id      = aws_vpc.main.id
  tags        = merge(local.common_tags, { Name = "${local.name_prefix}-db-sg" })
}

resource "aws_security_group" "utility" {
  name        = "${local.name_prefix}-utility-sg"
  description = "Ephemeral SSM jump/admin host"
  vpc_id      = aws_vpc.main.id
  tags        = merge(local.common_tags, { Name = "${local.name_prefix}-utility-sg" })
}

resource "aws_security_group" "vpce" {
  name        = "${local.name_prefix}-vpce-sg"
  description = "Interface VPC endpoints (HTTPS from VPC workloads)"
  vpc_id      = aws_vpc.main.id
  tags        = merge(local.common_tags, { Name = "${local.name_prefix}-vpce-sg" })
}

# --- ALB ---
resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
  description       = "HTTP from internet"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_serving" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.serving.id
  from_port                    = 8000
  to_port                      = 8000
  ip_protocol                  = "tcp"
  description                  = "ALB to serving tasks"
}

# --- Serving ---
resource "aws_vpc_security_group_ingress_rule" "serving_from_alb" {
  security_group_id            = aws_security_group.serving.id
  referenced_security_group_id = aws_security_group.alb.id
  from_port                    = 8000
  to_port                      = 8000
  ip_protocol                  = "tcp"
  description                  = "Serving port from ALB"
}

resource "aws_vpc_security_group_egress_rule" "serving_to_db" {
  security_group_id            = aws_security_group.serving.id
  referenced_security_group_id = aws_security_group.db.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Serving to PostgreSQL"
}

resource "aws_vpc_security_group_egress_rule" "serving_https_out" {
  security_group_id = aws_security_group.serving.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "HTTPS to AWS APIs/Bedrock/endpoints"
}

# --- Ingestion ---
resource "aws_vpc_security_group_egress_rule" "ingestion_to_db" {
  security_group_id            = aws_security_group.ingestion.id
  referenced_security_group_id = aws_security_group.db.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Ingestion worker to PostgreSQL"
}

resource "aws_vpc_security_group_egress_rule" "ingestion_https_out" {
  security_group_id = aws_security_group.ingestion.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "HTTPS to SQS/S3/Bedrock/endpoints"
}

# --- Database (zero 0.0.0.0/0 ingress) ---
resource "aws_vpc_security_group_ingress_rule" "db_from_serving" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.serving.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "PostgreSQL from serving"
}

resource "aws_vpc_security_group_ingress_rule" "db_from_ingestion" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.ingestion.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "PostgreSQL from ingestion"
}

resource "aws_vpc_security_group_ingress_rule" "db_from_utility" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.utility.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "PostgreSQL from SSM utility host"
}

# --- Utility EC2 (SSM-only, no SSH inbound) ---
resource "aws_vpc_security_group_egress_rule" "utility_to_db" {
  security_group_id            = aws_security_group.utility.id
  referenced_security_group_id = aws_security_group.db.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Utility host to PostgreSQL"
}

resource "aws_vpc_security_group_egress_rule" "utility_https_out" {
  security_group_id = aws_security_group.utility.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "HTTPS for SSM/ECR/package pulls"
}


resource "aws_vpc_security_group_egress_rule" "utility_to_serving" {
  security_group_id            = aws_security_group.utility.id
  referenced_security_group_id = aws_security_group.serving.id
  from_port                    = var.serving_port
  to_port                      = var.serving_port
  ip_protocol                  = "tcp"
  description                  = "SSM utility host to RAG/serving API"
}

resource "aws_vpc_security_group_ingress_rule" "serving_from_utility" {
  security_group_id            = aws_security_group.serving.id
  referenced_security_group_id = aws_security_group.utility.id
  from_port                    = var.serving_port
  to_port                      = var.serving_port
  ip_protocol                  = "tcp"
  description                  = "RAG/serving API from SSM utility host"
}

# --- VPC Endpoints ---
resource "aws_vpc_security_group_ingress_rule" "vpce_from_vpc" {
  security_group_id = aws_security_group.vpce.id
  cidr_ipv4         = aws_vpc.main.cidr_block
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "HTTPS from VPC workloads"
}



