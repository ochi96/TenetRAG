locals {
  web_ssm_params = {
    "web/endpoint_url"     = "http://${aws_lb.web.dns_name}"
    "web/alb_dns_name"     = aws_lb.web.dns_name
    "web/alb_arn"          = aws_lb.web.arn
    "web/target_group_arn" = aws_lb_target_group.rag.arn
  }
}

resource "aws_ssm_parameter" "web" {
  for_each = local.web_ssm_params

  name      = "${var.ssm_prefix}/${each.key}"
  type      = "String"
  value     = each.value
  overwrite = true
  tags      = local.common_tags
}
