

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
  vpc_security_group_ids  = [local.db_security_group_id]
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
