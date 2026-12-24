
# document upload s3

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


# DB Schema s3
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



resource "aws_s3_bucket_policy" "enforce_tls" {
  bucket = aws_s3_bucket.tfstate.id
  policy = data.aws_iam_policy_document.enforce_tls.json
}


# Artifacts


resource "aws_s3_bucket" "artifacts" {
  bucket = local.artifacts_bucket_name
  tags   = local.common_tags
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "artifacts_backups" {
  bucket = aws_s3_bucket.artifacts.id

  rule {
    id     = "expire-old-db-backup-versions"
    status = "Enabled"

    filter {
      prefix = "db-backups/"
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}






