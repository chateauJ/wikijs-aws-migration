# Viewer certificate for CloudFront (must live in us-east-1).
resource "aws_acm_certificate" "wiki" {
  provider          = aws.us_east_1
  domain_name       = "wiki.${var.domain}"
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Origin certificate for the ALB, regional.
resource "aws_acm_certificate" "origin" {
  domain_name       = "origin-wiki.${var.domain}"
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Static keys so for_each is known at plan time; each cert covers one name,
# so it has exactly one validation option.
locals {
  certificates = {
    wiki   = aws_acm_certificate.wiki
    origin = aws_acm_certificate.origin
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = local.certificates

  zone_id         = aws_route53_zone.main.zone_id
  name            = one(each.value.domain_validation_options).resource_record_name
  type            = one(each.value.domain_validation_options).resource_record_type
  records         = [one(each.value.domain_validation_options).resource_record_value]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "wiki" {
  provider                = aws.us_east_1
  certificate_arn         = aws_acm_certificate.wiki.arn
  validation_record_fqdns = [aws_route53_record.cert_validation["wiki"].fqdn]
}

resource "aws_acm_certificate_validation" "origin" {
  certificate_arn         = aws_acm_certificate.origin.arn
  validation_record_fqdns = [aws_route53_record.cert_validation["origin"].fqdn]
}
