

resource "aws_instance" "utility" {
  ami                         = data.aws_ami.al2023_arm64.id
  instance_type               = var.instance_type
  subnet_id                   = local.target_subnet_id
  vpc_security_group_ids      = [local.utility_security_group_id]
  iam_instance_profile        = aws_iam_instance_profile.utility.name
  associate_public_ip_address = true
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  user_data = <<-EOF
    #!/bin/bash
    set -euo pipefail
    exec > >(tee -a /var/log/utility-bootstrap.log) 2>&1

    dnf update -y
    dnf install -y postgresql17 python3-pip || dnf install -y postgresql16 python3-pip

    python3 -m pip install --no-cache-dir "boto3" "psycopg[binary]"

    dnf install -y -q docker || yum install -y -q docker || true
    systemctl enable --now docker || true
  
  EOF

  tags = merge(var.tags, {
    Name = var.name
  })
}
