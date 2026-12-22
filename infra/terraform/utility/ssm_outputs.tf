


locals {
  utility_ssm_params = {
    "utility/instance_id" = aws_instance.utility.id
    # "utility/private_ip"        = aws_instance.utility.private_ip
    # "utility/availability_zone" = aws_instance.utility.availability_zone
    # "utility/subnet_id"         = aws_instance.utility.subnet_id
    # "utility/security_group_id" = aws_security_group.utility.id
    # "utility/iam_role_name"     = aws_iam_role.utility_ec2.name
    # "utility/iam_role_arn"      = aws_iam_role.utility_ec2.arn
    # "utility/instance_profile"  = aws_iam_instance_profile.utility_ec2.name
  }
}

resource "aws_ssm_parameter" "utility" {
  for_each = local.utility_ssm_params

  name  = "${var.ssm_prefix}/${each.key}"
  type  = "String"
  value = each.value
  tags  = local.common_tags
}
