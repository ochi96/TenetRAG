

data "aws_ssm_parameter" "db_secret_arn" {
  name = "${var.ssm_prefix}/db/secret_arn"
}

data "aws_caller_identity" "current" {

}

data "aws_ssm_parameter" "vpc_id" {
  name = "${var.ssm_prefix}/network/vpc_id"
}

data "aws_ssm_parameter" "public_subnet_ids" {
  name = "${var.ssm_prefix}/network/public_subnet_ids"
}

data "aws_ssm_parameter" "db_security_group_id" {
  name = "${var.ssm_prefix}/db/security_group_id"
}

data "aws_ssm_parameter" "db_schema_bucket" {
  name = "${var.ssm_prefix}/bootstrap/buckets/db_schema_name"

}

data "aws_ssm_parameter" "db_schema_bucket_arn" {
  name = "${var.ssm_prefix}/bootstrap/buckets/db_schema_arn"

}
