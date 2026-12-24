data "aws_caller_identity" "current" {}




locals {
  state_bucket_name = "${var.project_name}-tfstate-${data.aws_caller_identity.current.account_id}"
  common_tags = merge(
    {
      Project   = var.project_name
      Layer     = "bootstrap"
      ManagedBy = "terraform"
    },
    var.tags
  )
}



locals {
  artifacts_bucket_name = lower("tenetrag-dev-artifacts-${data.aws_caller_identity.current.account_id}")
}
