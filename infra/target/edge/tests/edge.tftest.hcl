# Offline unit tests: mock providers, no AWS calls. Run with `make test`.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_resource "aws_cloudfront_distribution" {
    defaults = {
      arn            = "arn:aws:cloudfront::111122223333:distribution/E123TEST"
      domain_name    = "d111111abcdef8.cloudfront.net"
      hosted_zone_id = "Z2FDTNDATAQYW2"
    }
  }

}

mock_provider "aws" {
  alias = "us_east_1"

  mock_resource "aws_wafv2_web_acl" {
    defaults = { arn = "arn:aws:wafv2:us-east-1:111122223333:global/webacl/wikijs-edge/abc" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-east-1:111122223333:log-group:test" }
  }
  mock_resource "aws_cloudwatch_log_delivery_destination" {
    defaults = { arn = "arn:aws:logs:us-east-1:111122223333:delivery-destination:wikijs-cloudfront" }
  }
}

override_data {
  target = data.terraform_remote_state.foundation
  values = {
    outputs = {
      hosted_zone_id       = "ZHOSTED"
      wiki_certificate_arn = "arn:aws:acm:us-east-1:111122223333:certificate/wiki"
    }
  }
}

override_data {
  target = data.terraform_remote_state.compute
  values = {
    outputs = {
      origin_hostname = "origin-wiki.chaujason.dev"
      origin_header   = { name = "X-Origin-Verify", value = "s3cretHeaderValueForTests0123456789abcdef" }
    }
  }
}

run "origin_is_the_alb_over_https_with_the_secret_header" {
  command = apply

  assert {
    condition = (
      one(aws_cloudfront_distribution.wiki.origin).domain_name == "origin-wiki.chaujason.dev" &&
      one(aws_cloudfront_distribution.wiki.origin).custom_origin_config[0].origin_protocol_policy == "https-only" &&
      one(aws_cloudfront_distribution.wiki.origin).custom_origin_config[0].origin_ssl_protocols == toset(["TLSv1.2"])
    )
    error_message = "The only origin must be origin-wiki.<domain> (the ALB), over HTTPS only."
  }

  assert {
    condition = (
      [for h in one(aws_cloudfront_distribution.wiki.origin).custom_header : [h.name, h.value]] ==
      [["X-Origin-Verify", "s3cretHeaderValueForTests0123456789abcdef"]]
    )
    error_message = "CloudFront must send the compute layer's X-Origin-Verify header, or the ALB answers 403."
  }
}

run "dynamic_uncached_static_cached" {
  command = apply

  assert {
    condition = (
      aws_cloudfront_distribution.wiki.default_cache_behavior[0].cache_policy_id == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" &&
      aws_cloudfront_distribution.wiki.default_cache_behavior[0].origin_request_policy_id == "b689b0a8-53d0-40ab-baf2-68738e2966ac" &&
      contains(aws_cloudfront_distribution.wiki.default_cache_behavior[0].allowed_methods, "POST") &&
      aws_cloudfront_distribution.wiki.default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https"
    )
    error_message = "Dynamic paths: no caching, viewer requests (minus Host) forwarded, POST allowed for GraphQL, HTTPS only."
  }

  assert {
    condition = (
      length(aws_cloudfront_distribution.wiki.ordered_cache_behavior) == 1 &&
      aws_cloudfront_distribution.wiki.ordered_cache_behavior[0].path_pattern == "/_assets/*" &&
      aws_cloudfront_distribution.wiki.ordered_cache_behavior[0].cache_policy_id == "658327ea-f89d-4fab-a63d-7e88639e58f6" &&
      aws_cloudfront_distribution.wiki.ordered_cache_behavior[0].allowed_methods == toset(["GET", "HEAD"])
    )
    error_message = "Wiki.js static assets (/_assets/*) must be cached at the edge, read-only."
  }

  assert {
    condition = alltrue([
      aws_cloudfront_distribution.wiki.default_cache_behavior[0].response_headers_policy_id == "67f7725c-6f97-4210-82d7-5512b31e9d03",
      aws_cloudfront_distribution.wiki.ordered_cache_behavior[0].response_headers_policy_id == "67f7725c-6f97-4210-82d7-5512b31e9d03",
    ])
    error_message = "Every behavior must add the managed security headers (HSTS, nosniff, frame options)."
  }
}

run "viewer_name_and_certificate" {
  command = apply

  assert {
    condition = (
      aws_cloudfront_distribution.wiki.aliases == toset(["wiki.chaujason.dev"]) &&
      aws_cloudfront_distribution.wiki.viewer_certificate[0].acm_certificate_arn == "arn:aws:acm:us-east-1:111122223333:certificate/wiki" &&
      aws_cloudfront_distribution.wiki.viewer_certificate[0].ssl_support_method == "sni-only" &&
      aws_cloudfront_distribution.wiki.viewer_certificate[0].minimum_protocol_version == "TLSv1.2_2021"
    )
    error_message = "wiki.<domain> must be served with the foundation's us-east-1 certificate, TLS 1.2+."
  }
}

run "waf_rules" {
  command = apply

  assert {
    condition = (
      aws_wafv2_web_acl.edge.scope == "CLOUDFRONT" &&
      aws_cloudfront_distribution.wiki.web_acl_id == aws_wafv2_web_acl.edge.arn &&
      length(aws_wafv2_web_acl.edge.default_action[0].allow) == 1
    )
    error_message = "A CLOUDFRONT-scope web ACL must be attached to the distribution."
  }

  assert {
    condition = (
      toset([for r in aws_wafv2_web_acl.edge.rule : r.name if length(r.statement[0].managed_rule_group_statement) > 0]) ==
      toset(["AWSManagedRulesCommonRuleSet", "AWSManagedRulesKnownBadInputsRuleSet", "AWSManagedRulesSQLiRuleSet"])
    )
    error_message = "The managed rule groups must be Common, KnownBadInputs and SQLi (the done-when test is SQLi)."
  }

  assert {
    condition = alltrue([
      for r in aws_wafv2_web_acl.edge.rule : length(r.override_action[0].none) == 1
      if length(r.statement[0].managed_rule_group_statement) > 0
    ])
    error_message = "Managed rule groups must enforce their own actions (override none), not only count."
  }

  assert {
    condition = (
      toset(flatten([
        for r in aws_wafv2_web_acl.edge.rule : [
          for o in try(r.statement[0].managed_rule_group_statement[0].rule_action_override, []) : o.name
          if length(o.action_to_use[0].count) == 1
        ]
      ])) == toset(["SizeRestrictions_BODY", "CrossSiteScripting_BODY", "SQLi_BODY"])
    )
    error_message = "Only the body rules that block legitimate page saves may be downgraded to Count."
  }

  assert {
    condition = anytrue([
      for r in aws_wafv2_web_acl.edge.rule :
      length(r.action) == 1 && length(r.action[0].block) == 1 &&
      try(r.statement[0].rate_based_statement[0].limit, 0) == 2000 &&
      try(r.statement[0].rate_based_statement[0].aggregate_key_type, "") == "IP"
    ])
    error_message = "A rate-based rule must block a client IP above rate_limit requests per 5 minutes."
  }
}

run "aws_record_is_weight_zero" {
  command = apply

  assert {
    condition = (
      aws_route53_record.aws.zone_id == "ZHOSTED" &&
      aws_route53_record.aws.name == "wiki.chaujason.dev" &&
      aws_route53_record.aws.type == "A" &&
      aws_route53_record.aws.set_identifier == "aws" &&
      aws_route53_record.aws.weighted_routing_policy[0].weight == 0
    )
    error_message = "The `aws` record must be a weight-0 A record for wiki.<domain> in the imported zone (#10 moves weights)."
  }

  assert {
    condition = (
      aws_route53_record.aws.alias[0].name == "d111111abcdef8.cloudfront.net" &&
      aws_route53_record.aws.alias[0].zone_id == "Z2FDTNDATAQYW2"
    )
    error_message = "The `aws` record must alias the distribution."
  }

  assert {
    condition     = !aws_cloudfront_distribution.wiki.is_ipv6_enabled
    error_message = "No IPv6 before the cutover: legacy has no AAAA answer, so an aws-only AAAA set would bypass it."
  }
}

run "logs_without_session_cookies" {
  command = apply

  assert {
    condition = (
      startswith(aws_cloudwatch_log_group.waf.name, "aws-waf-logs-") &&
      aws_wafv2_web_acl_logging_configuration.edge.log_destination_configs == toset([aws_cloudwatch_log_group.waf.arn]) &&
      toset([for f in aws_wafv2_web_acl_logging_configuration.edge.redacted_fields : f.single_header[0].name]) == toset(["cookie", "authorization"])
    )
    error_message = "WAF logs must go to an aws-waf-logs- group with cookies and Authorization redacted."
  }

  assert {
    condition = (
      aws_cloudwatch_log_delivery_source.cloudfront.resource_arn == aws_cloudfront_distribution.wiki.arn &&
      aws_cloudwatch_log_delivery_source.cloudfront.log_type == "ACCESS_LOGS" &&
      !contains(aws_cloudwatch_log_delivery.cloudfront.record_fields, "cs(Cookie)")
    )
    error_message = "CloudFront access logs must be delivered without the cookie field."
  }

  assert {
    condition     = aws_cloudwatch_log_group.waf.retention_in_days == 7 && aws_cloudwatch_log_group.cloudfront.retention_in_days == 7
    error_message = "Edge logs keep 7 days."
  }
}

run "weight_bounds" {
  command = plan

  variables {
    aws_weight = 256
  }

  expect_failures = [var.aws_weight]
}

run "rate_limit_floor" {
  command = plan

  variables {
    rate_limit = 50
  }

  expect_failures = [var.rate_limit]
}
