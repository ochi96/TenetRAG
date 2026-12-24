

data "aws_iam_policy_document" "utility_ec2_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "utility" {
  name               = "${local.name_prefix}-utility-ec2-role"
  assume_role_policy = data.aws_iam_policy_document.utility_ec2_assume.json
  tags               = local.common_tags
}

# Required for AWS Systems Manager (SSM) Session Manager / zero-inbound-port access
resource "aws_iam_role_policy_attachment" "utility_ssm_core" {
  role       = aws_iam_role.utility.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "utility_schema_access" {
  statement {
    sid       = "ListSchemaBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [local.schema_bucket_arn]
  }

  statement {
    sid       = "ReadSchemaObjects"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${local.schema_bucket_arn}/*"]
  }

  statement {
    sid    = "ReadBootstrapAndDbSsmParams"
    effect = "Allow"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath",
    ]
    resources = [
      "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/${local.ssm_base}/bootstrap/*",
      "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/${local.ssm_base}/db/*",
    ]
  }

  statement {
    sid     = "ReadDbSecret"
    effect  = "Allow"
    actions = ["secretsmanager:GetSecretValue"]
    resources = ["arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:/tenetrag/${var.environment}/db/*"
    ]
  }
}

resource "aws_iam_role_policy" "utility_schema_access" {
  name   = "${local.name_prefix}-utility-schema-access"
  role   = aws_iam_role.utility.id
  policy = data.aws_iam_policy_document.utility_schema_access.json
}

resource "aws_iam_instance_profile" "utility" {
  name = "${local.name_prefix}-utility-ec2-profile"
  role = aws_iam_role.utility.name
  tags = local.common_tags
}



data "aws_iam_policy_document" "utility_artifacts_access" {
  statement {
    sid       = "ListArtifactsBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [local.artifacts_bucket_arn]
  }

  statement {
    sid     = "ReadWriteArtifactsObjects"
    effect  = "Allow"
    actions = ["s3:GetObject", "s3:PutObject"]
    resources = [
      "${local.artifacts_bucket_arn}/db-backups/*",
    ]
  }
}

resource "aws_iam_role_policy" "utility_artifacts_access" {
  name   = "${local.name_prefix}-utility-artifacts-access"
  role   = aws_iam_role.utility.id
  policy = data.aws_iam_policy_document.utility_artifacts_access.json
}
