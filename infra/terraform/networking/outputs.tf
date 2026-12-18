output "vpc_id" {
  description = "ID of the provisioned VPC"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC"
  value       = aws_vpc.main.cidr_block
}

output "availability_zones" {
  description = "List of Availability Zones used across tiers"
  value       = local.azs
}

output "public_subnet_ids" {
  description = "List of public subnet IDs ordered by AZ"
  value       = [for az in local.azs : aws_subnet.public[az].id]
}

output "private_subnet_ids" {
  description = "List of private workload subnet IDs ordered by AZ"
  value       = [for az in local.azs : aws_subnet.private[az].id]
}

output "database_subnet_ids" {
  description = "List of isolated database subnet IDs ordered by AZ"
  value       = [for az in local.azs : aws_subnet.database[az].id]
}

output "alb_security_group_id" {
  description = "Security group ID for internet-facing load balancers"
  value       = aws_security_group.alb.id
}

output "workload_security_group_id" {
  description = "Base security group ID for private ECS/application workloads"
  value       = aws_security_group.workload.id
}

output "database_security_group_id" {
  description = "Security group ID for database/proxy tier"
  value       = aws_security_group.database.id
}

output "ssm_network_parameter_names" {
  description = "SSM Parameter Store paths written by the networking layer."
  value       = keys(aws_ssm_parameter.network)
}
