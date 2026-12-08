# Edge logs, both in us-east-1 CloudWatch Logs with 7-day retention, destroyed with the layer.
# CloudFront access logs use standard logging v2 (no S3 log bucket with ACLs to manage).
# Session cookies (Wiki.js's JWT) and Authorization headers are left out of both.

resource "aws_cloudwatch_log_group" "waf" {
  provider          = aws.us_east_1
  name              = "aws-waf-logs-${local.name}-edge" # WAF requires the aws-waf-logs- prefix
  retention_in_days = 7

  #checkov:skip=CKV_AWS_158:AWS managed encryption (ADR-001 footnote 1).
  #checkov:skip=CKV_AWS_338:Dev logs; 7 days is enough and the layer is destroyed per session.
}

resource "aws_wafv2_web_acl_logging_configuration" "edge" {
  provider                = aws.us_east_1
  resource_arn            = aws_wafv2_web_acl.edge.arn
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]

  redacted_fields {
    single_header {
      name = "cookie"
    }
  }

  redacted_fields {
    single_header {
      name = "authorization"
    }
  }
}

resource "aws_cloudwatch_log_group" "cloudfront" {
  provider          = aws.us_east_1
  name              = "/cloudfront/${local.name}"
  retention_in_days = 7

  #checkov:skip=CKV_AWS_158:AWS managed encryption (ADR-001 footnote 1).
  #checkov:skip=CKV_AWS_338:Dev logs; 7 days is enough and the layer is destroyed per session.
}

resource "aws_cloudwatch_log_delivery_source" "cloudfront" {
  provider     = aws.us_east_1
  name         = "${local.name}-cloudfront"
  log_type     = "ACCESS_LOGS"
  resource_arn = aws_cloudfront_distribution.wiki.arn
}

resource "aws_cloudwatch_log_delivery_destination" "cloudfront" {
  provider      = aws.us_east_1
  name          = "${local.name}-cloudfront"
  output_format = "json"

  delivery_destination_configuration {
    destination_resource_arn = aws_cloudwatch_log_group.cloudfront.arn
  }
}

locals {
  # Every standard-logging field except cs(Cookie).
  cloudfront_log_fields = [
    "date", "time", "x-edge-location", "sc-bytes", "c-ip", "cs-method", "cs(Host)",
    "cs-uri-stem", "sc-status", "cs(Referer)", "cs(User-Agent)", "cs-uri-query",
    "x-edge-result-type", "x-edge-request-id", "x-host-header", "cs-protocol", "cs-bytes",
    "time-taken", "x-forwarded-for", "ssl-protocol", "ssl-cipher", "x-edge-response-result-type",
    "cs-protocol-version", "c-port", "time-to-first-byte", "x-edge-detailed-result-type",
    "sc-content-type", "sc-content-len",
  ]
}

resource "aws_cloudwatch_log_delivery" "cloudfront" {
  provider                 = aws.us_east_1
  delivery_source_name     = aws_cloudwatch_log_delivery_source.cloudfront.name
  delivery_destination_arn = aws_cloudwatch_log_delivery_destination.cloudfront.arn
  record_fields            = local.cloudfront_log_fields
}
