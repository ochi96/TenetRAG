


locals {
  utility_ssm_params = {
    "utility/instance_id"      = aws_instance.utility.id
    "utility/iam_role_name"    = aws_iam_role.utility.name
    "utility/iam_role_arn"     = aws_iam_role.utility.arn
    "utility/instance_profile" = aws_iam_instance_profile.utility.name
  }
}

resource "aws_ssm_parameter" "utility" {
  for_each = local.utility_ssm_params

  name  = "${var.ssm_prefix}/${each.key}"
  type  = "String"
  value = each.value
  tags  = local.common_tags
}
