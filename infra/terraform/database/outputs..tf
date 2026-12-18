output "db_endpoint" {
  value = aws_db_instance.postgres.address
}

output "db_security_group_id" {
  value = aws_security_group.postgres.id
}

output "secret_arn" {
  value = aws_secretsmanager_secret.db_credentials.arn
}

output "ssm_parameters" {
  value = [
    aws_ssm_parameter.db_host.name,
    aws_ssm_parameter.db_port.name,
    aws_ssm_parameter.db_name.name,
  ]
}
