

data "aws_ssm_parameter" "vpc_id" {
  name = "${var.ssm_prefix}/network/vpc_id"
}

data "aws_ssm_parameter" "private_db_subnet_ids" {
  name = "${var.ssm_prefix}/network/private_db_subnet_ids"
}

data "aws_ssm_parameter" "workload_security_group_id" {
  name = "${var.ssm_prefix}/network/workload_security_group_id"
}

locals {
  vpc_id                = trimspace(data.aws_ssm_parameter.vpc_id.value)
  private_db_subnet_ids = jsondecode(data.aws_ssm_parameter.private_db_subnet_ids.value)
  workload_sg_id        = trimspace(data.aws_ssm_parameter.workload_security_group_id.value)
  allowed_sg_ids        = distinct(concat(var.allowed_security_group_ids, [local.workload_sg_id]))
}

resource "random_password" "db_password" {
  length           = 24
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_db_subnet_group" "private" {
  name       = "${var.db_identifier}-private-subnets"
  subnet_ids = local.private_db_subnet_ids

  tags = merge(var.tags, {
    Name = "${var.db_identifier}-private-subnets"
  })
}

resource "aws_security_group" "postgres" {
  name        = "${var.db_identifier}-sg"
  description = "Allow PostgreSQL access from approved private workloads only"
  vpc_id      = local.vpc_id

  dynamic "ingress" {
    for_each = toset(local.allowed_sg_ids)
    content {
      description     = "PostgreSQL from approved SG"
      from_port       = 5432
      to_port         = 5432
      protocol        = "tcp"
      security_groups = [ingress.value]
    }
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, {
    Name = "${var.db_identifier}-sg"
  })
}

resource "aws_db_instance" "postgres" {
  identifier              = var.db_identifier
  engine                  = "postgres"
  engine_version          = var.engine_version
  instance_class          = var.instance_class
  allocated_storage       = var.allocated_storage
  storage_type            = "gp3"
  storage_encrypted       = true
  db_name                 = var.db_name
  username                = var.db_username
  password                = random_password.db_password.result
  db_subnet_group_name    = aws_db_subnet_group.private.name
  vpc_security_group_ids  = [aws_security_group.postgres.id]
  multi_az                = false
  publicly_accessible     = false
  backup_retention_period = 1
  skip_final_snapshot     = var.skip_final_snapshot
  apply_immediately       = true
  deletion_protection     = false

  tags = merge(var.tags, {
    Name = var.db_identifier
  })
}
