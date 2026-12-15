output "db_cluster_id" {
  description = "Aurora PostgreSQL cluster identifier"
  value       = aws_rds_cluster.main.id
}

output "db_cluster_endpoint" {
  description = "Primary writer endpoint for the Aurora PostgreSQL cluster"
  value       = aws_rds_cluster.main.endpoint
}

output "db_reader_endpoint" {
  description = "Reader endpoint for read-only retrieval queries"
  value       = aws_rds_cluster.main.reader_endpoint
}

output "db_proxy_endpoint" {
  description = "RDS Proxy endpoint when enable_rds_proxy is true, otherwise falls back to writer endpoint"
  value       = var.enable_rds_proxy ? aws_db_proxy.main[0].endpoint : aws_rds_cluster.main.endpoint
}

output "db_port" {
  description = "PostgreSQL port"
  value       = aws_rds_cluster.main.port
}

output "db_name" {
  description = "PostgreSQL database name"
  value       = aws_rds_cluster.main.database_name
}

output "db_secret_arn" {
  description = "Secrets Manager ARN containing PostgreSQL credentials"
  value       = aws_secretsmanager_secret.db_credentials.arn
}

output "database_security_group_id" {
  description = "Database security group ID forwarded for downstream consumers"
  value       = local.database_security_group_id
}
