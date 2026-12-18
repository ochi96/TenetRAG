

data "aws_ssm_parameter" "vpc_id" {
  name = "${var.ssm_prefix}/network/vpc_id"
}

data "aws_ssm_parameter" "public_subnet_ids" {
  name = "${var.ssm_prefix}/network/public_subnet_ids"
}

data "aws_ssm_parameter" "db_security_group_id" {
  name = "${var.ssm_prefix}/db/security_group_id"
}

data "aws_ssm_parameter" "db_secret_arn" {
  name = "${var.ssm_prefix}/db/secret_arn"
}

data "aws_ami" "al2023_arm64" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-6.1-arm64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  vpc_id               = trimspace(data.aws_ssm_parameter.vpc_id.value)
  public_subnet_ids    = jsondecode(data.aws_ssm_parameter.public_subnet_ids.value)
  target_subnet_id     = local.public_subnet_ids[0]
  db_security_group_id = trimspace(data.aws_ssm_parameter.db_security_group_id.value)
  secret_arn           = trimspace(data.aws_ssm_parameter.db_secret_arn.value)
}

resource "aws_security_group" "utility" {
  name        = "${var.name}-sg"
  description = "Ephemeral public-subnet utility EC2; no inbound ports, SSM-managed"
  vpc_id      = local.vpc_id

  egress {
    description = "Outbound HTTPS for SSM/AWS APIs and PostgreSQL to RDS"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, {
    Name = "${var.name}-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "db_from_utility" {
  security_group_id            = local.db_security_group_id
  referenced_security_group_id = aws_security_group.utility.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "PostgreSQL from ephemeral utility EC2"
}

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "utility" {
  name               = "${var.name}-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.utility.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "utility_db_access" {
  statement {
    sid     = "ReadDbParams"
    actions = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = [
      "arn:aws:ssm:${var.aws_region}:*:parameter${var.ssm_prefix}/db/*"
    ]
  }

  statement {
    sid       = "ReadDbSecret"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.secret_arn]
  }
}

resource "aws_iam_role_policy" "utility_db_access" {
  name   = "${var.name}-db-access"
  role   = aws_iam_role.utility.name
  policy = data.aws_iam_policy_document.utility_db_access.json
}

resource "aws_iam_instance_profile" "utility" {
  name = "${var.name}-profile"
  role = aws_iam_role.utility.name
  tags = var.tags
}

resource "aws_instance" "utility" {
  ami                         = data.aws_ami.al2023_arm64.id
  instance_type               = var.instance_type
  subnet_id                   = local.target_subnet_id
  vpc_security_group_ids      = [aws_security_group.utility.id]
  iam_instance_profile        = aws_iam_instance_profile.utility.name
  associate_public_ip_address = true
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  user_data = <<-EOF
    #!/bin/bash
    dnf update -y
    dnf install -y postgresql17 python3-pip
  EOF

  tags = merge(var.tags, {
    Name = var.name
  })
}


locals {
  normalized_schema_prefix = trim(var.schema_key_prefix, "/")
  schema_object_arn = (
    local.normalized_schema_prefix == ""
    ? "arn:aws:s3:::${var.schema_bucket_name}/*"
    : "arn:aws:s3:::${var.schema_bucket_name}/${local.normalized_schema_prefix}/*"
  )
}

data "aws_iam_policy_document" "utility_s3_schema_access" {
  statement {
    sid       = "ListSchemaBucket"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.schema_bucket_name}"]

    dynamic "condition" {
      for_each = local.normalized_schema_prefix == "" ? [] : [1]
      content {
        test     = "StringLike"
        variable = "s3:prefix"
        values = [
          local.normalized_schema_prefix,
          "${local.normalized_schema_prefix}/*",
        ]
      }
    }
  }

  statement {
    sid       = "ReadSchemaObjects"
    actions   = ["s3:GetObject"]
    resources = [local.schema_object_arn]
  }
}

resource "aws_iam_role_policy" "utility_s3_schema_access" {
  name   = "${var.name}-s3-schema-access"
  role   = aws_iam_role.utility.name
  policy = data.aws_iam_policy_document.utility_s3_schema_access.json
}
