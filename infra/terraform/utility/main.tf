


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
  schema_bucket_name   = trimspace(data.aws_ssm_parameter.db_schema_bucket.value)
  schema_bucket_arn    = trimspace(data.aws_ssm_parameter.db_schema_bucket_arn.value)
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
    dnf install -y postgresql17 python3-pip pyscopg boto3
  EOF

  tags = merge(var.tags, {
    Name = var.name
  })
}
