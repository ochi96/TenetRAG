
resource "aws_secretsmanager_secret" "db_credentials" {
  name                    = var.secret_name
  recovery_window_in_days = 0
  tags                    = var.tags
}

resource "aws_secretsmanager_secret_version" "db_credentials" {
  secret_id = aws_secretsmanager_secret.db_credentials.id
  secret_string = jsonencode({
    username = var.db_username
    password = random_password.db_password.result
  })
}

resource "aws_ssm_parameter" "db_host" {
  name      = "${var.ssm_prefix}/db/host"
  type      = "String"
  value     = aws_db_instance.postgres.address
  overwrite = true
  tags      = var.tags
}

resource "aws_ssm_parameter" "db_port" {
  name      = "${var.ssm_prefix}/db/port"
  type      = "String"
  value     = tostring(aws_db_instance.postgres.port)
  overwrite = true
  tags      = var.tags
}

resource "aws_ssm_parameter" "db_name" {
  name      = "${var.ssm_prefix}/db/name"
  type      = "String"
  value     = var.db_name
  overwrite = true
  tags      = var.tags
}

resource "aws_ssm_parameter" "db_security_group_id" {
  name      = "${var.ssm_prefix}/db/security_group_id"
  type      = "String"
  value     = aws_security_group.postgres.id
  overwrite = true
  tags      = var.tags
}

resource "aws_ssm_parameter" "db_secret_arn" {
  name      = "${var.ssm_prefix}/db/secret_arn"
  type      = "String"
  value     = aws_secretsmanager_secret.db_credentials.arn
  overwrite = true
  tags      = var.tags
}
