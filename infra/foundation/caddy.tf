# Caddy's data dir from the legacy host (Issue #3): Let's Encrypt account key and certificates.
# It lives here because infra/legacy is destroyed every session, and re-issuing a production
# certificate on each rebuild would hit the 5-duplicate-certificates-per-week limit.
# Private, SSE-S3, TLS only; only the legacy instance role reads and writes it (infra/legacy).
resource "aws_s3_bucket" "caddy" {
  bucket = "wikijs-aws-migration-caddy-${local.account_id}"
}

resource "aws_s3_bucket_versioning" "caddy" {
  bucket = aws_s3_bucket.caddy.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "caddy" {
  bucket = aws_s3_bucket.caddy.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "caddy" {
  bucket = aws_s3_bucket.caddy.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "caddy" {
  bucket = aws_s3_bucket.caddy.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Current objects are kept (the certs must survive); overwritten versions go after 30 days.
resource "aws_s3_bucket_lifecycle_configuration" "caddy" {
  bucket = aws_s3_bucket.caddy.id

  rule {
    id     = "old-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "caddy_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.caddy.arn, "${aws_s3_bucket.caddy.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "caddy" {
  bucket = aws_s3_bucket.caddy.id
  policy = data.aws_iam_policy_document.caddy_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.caddy]
}
