locals {
  network_ssm_params = {
    "${var.ssm_prefix}/network/vpc_id"                      = aws_vpc.main.id
    "${var.ssm_prefix}/network/public_subnet_ids"           = jsonencode(aws_subnet.public[*].id)
    "${var.ssm_prefix}/network/private_workload_subnet_ids" = jsonencode(aws_subnet.private_workload[*].id)
    "${var.ssm_prefix}/network/private_db_subnet_ids"       = jsonencode(aws_subnet.private_db[*].id)
    "${var.ssm_prefix}/network/alb_security_group_id"       = aws_security_group.alb.id
    "${var.ssm_prefix}/network/serving_security_group_id"   = aws_security_group.serving.id
    "${var.ssm_prefix}/network/ingestion_security_group_id" = aws_security_group.ingestion.id
    "${var.ssm_prefix}/network/db_security_group_id"        = aws_security_group.db.id
    "${var.ssm_prefix}/network/utility_security_group_id"   = aws_security_group.utility.id
    "${var.ssm_prefix}/network/vpce_security_group_id"      = aws_security_group.vpce.id
  }
}

resource "aws_ssm_parameter" "network" {
  for_each = var.publish_ssm_parameters ? local.network_ssm_params : {}

  name      = each.key
  type      = "String"
  value     = each.value
  overwrite = true

  tags = merge(local.common_tags, { Layer = "networking" })
}
