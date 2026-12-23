

data "aws_ssm_parameter" "private_db_subnet_ids" {
  name = "${var.ssm_prefix}/network/private_db_subnet_ids"
}

data "aws_ssm_parameter" "database_security_group_id" {
  name = "${var.ssm_prefix}/network/db_security_group_id"

}


locals {
  private_db_subnet_ids = jsondecode(data.aws_ssm_parameter.private_db_subnet_ids.value)
  db_security_group_id  = trimspace(data.aws_ssm_parameter.database_security_group_id.value)
}
