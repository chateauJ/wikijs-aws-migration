# The zone was created by the Route 53 registrar when Jason registered the domain.
# Terraform adopts it and must never create or destroy it (ADR-001, ADR-002).
import {
  to = aws_route53_zone.main
  id = var.hosted_zone_id
}

resource "aws_route53_zone" "main" {
  name    = var.domain
  comment = "HostedZone created by Route53 Registrar"

  lifecycle {
    prevent_destroy = true
  }
}
