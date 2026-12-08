# ADR-002: wiki.<domain> has two weighted records, TTL 60 from day one. This is `legacy`
# (A -> Elastic IP); #8 adds `aws` (alias -> CloudFront) at weight 0. Caddy's first certificate
# must be issued while this is the only record, or ACME's HTTP-01 check may land on CloudFront.
resource "aws_route53_record" "legacy" {
  zone_id        = local.foundation.hosted_zone_id
  name           = local.site_host
  type           = "A"
  ttl            = 60
  set_identifier = "legacy"
  records        = [aws_eip.host.public_ip]

  weighted_routing_policy {
    weight = 100
  }
}
