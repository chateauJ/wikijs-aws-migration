# ADR-002: the second weighted record for wiki.<domain>, next to infra/legacy's `legacy`
# (A -> Elastic IP, weight 100). At weight 0, Route 53 never returns it while `legacy` has a
# non-zero weight. No AAAA record: `legacy` has no IPv6 answer, so an AAAA set would hold
# only `aws`, and IPv6 clients would reach CloudFront before the cutover.
resource "aws_route53_record" "aws" {
  zone_id        = local.foundation.hosted_zone_id
  name           = local.site_host
  type           = "A"
  set_identifier = "aws"

  weighted_routing_policy {
    weight = var.aws_weight
  }

  alias {
    name                   = aws_cloudfront_distribution.wiki.domain_name
    zone_id                = aws_cloudfront_distribution.wiki.hosted_zone_id
    evaluate_target_health = false # not supported for CloudFront aliases
  }

  # The cutover owns the weight after create (#10): `make cutover` / `make rollback` flip both
  # records in one Route 53 change batch, and an apply must not flip them back.
  lifecycle {
    ignore_changes = [weighted_routing_policy]
  }
}
