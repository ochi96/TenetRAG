data "aws_caller_identity" "current" {}



resource "aws_s3_bucket" "doc_uploads" {
  bucket = "${var.project_name}-${var.env}-doc-uploads-${data.aws_caller_identity.current.account_id}"
  tags   = merge(var.tags, { Purpose = "doc-uploads" })
}

resource "aws_s3_bucket_versioning" "doc_uploads" {
  bucket = aws_s3_bucket.doc_uploads.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "doc_uploads" {
  bucket = aws_s3_bucket.doc_uploads.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "doc_uploads" {
  bucket                  = aws_s3_bucket.doc_uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket" "db_schema" {
  bucket = "${var.project_name}-${var.env}-db-schema-${data.aws_caller_identity.current.account_id}"
  tags   = merge(var.tags, { Purpose = "db-schema-artifacts" })
}

resource "aws_s3_bucket_versioning" "db_schema" {
  bucket = aws_s3_bucket.db_schema.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "db_schema" {
  bucket = aws_s3_bucket.db_schema.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "db_schema" {
  bucket                  = aws_s3_bucket.db_schema.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}



# Create tf state buckets and layers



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

resource "aws_s3_bucket" "tfstate" {
  bucket = local.state_bucket_name
  tags   = local.common_tags
}


resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "enforce_tls" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    resources = [
      aws_s3_bucket.tfstate.arn,
      "${aws_s3_bucket.tfstate.arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "enforce_tls" {
  bucket = aws_s3_bucket.tfstate.id
  policy = data.aws_iam_policy_document.enforce_tls.json
}



# Create ecr repositories for docker images


resource "aws_ecr_repository" "repos" {
  for_each = var.ecr_repositories

  name                 = "${var.project_name}-${var.env}-${each.value}"
  image_tag_mutability = var.ecr_image_tag_mutability

  image_scanning_configuration {
    scan_on_push = var.ecr_scan_on_push
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = merge(local.common_tags, {
    Name      = "${var.project_name}-${var.env}-${each.value}"
    ImageRole = each.key
  })
}

resource "aws_ecr_lifecycle_policy" "images" {
  for_each = aws_ecr_repository.repos

  repository = each.value.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after 1 day"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 1
        }
        action = {
          type = "expire"
        }
      },
      {
        rulePriority = 2
        description  = "Retain only the most recent N tagged images"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["v", "sha-", "latest"]
          countType     = "imageCountMoreThan"
          countNumber   = var.ecr_keep_tagged_images
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}




