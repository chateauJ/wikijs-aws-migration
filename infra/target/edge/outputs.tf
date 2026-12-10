output "distribution_domain_name" {
  description = "For the #8 check: curl https://wiki.<domain> --connect-to ::<this>."
  value       = aws_cloudfront_distribution.wiki.domain_name
}

output "distribution_id" {
  description = "For cache invalidations and the cutover (#10)."
  value       = aws_cloudfront_distribution.wiki.id
}

output "web_acl_arn" {
  value = aws_wafv2_web_acl.edge.arn
}

output "hosted_zone_id" {
  description = "The zone holding wiki.<domain>'s weighted records, for `make cutover`/`make rollback` (#10)."
  value       = local.foundation.hosted_zone_id
}

output "aws_record" {
  description = "The `aws` weighted record. `weight` is the weight at create; the cutover (#10) changes the live one."
  value       = { fqdn = aws_route53_record.aws.fqdn, set_identifier = aws_route53_record.aws.set_identifier, weight = var.aws_weight }
}
