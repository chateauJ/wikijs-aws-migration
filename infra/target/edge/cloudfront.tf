# CloudFront in front of the compute layer's ALB (origin-wiki.<domain>). The ALB answers 403
# unless the request carries the secret X-Origin-Verify header, which only this distribution
# sends, and its SG admits only CloudFront's origin-facing prefix list.

# AWS managed policies, by their fixed global IDs (checked with `aws cloudfront list-*-policies
# --type managed`). IDs rather than data-source lookups so the offline tests can assert them.
locals {
  policy = {
    caching_disabled  = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" # Managed-CachingDisabled
    caching_optimized = "658327ea-f89d-4fab-a63d-7e88639e58f6" # Managed-CachingOptimized: honors origin max-age
    # Everything the viewer sent except Host: CloudFront then uses the origin's own name for
    # SNI, the certificate check and Host, which is what the ALB's origin-wiki certificate covers.
    all_viewer_except_host = "b689b0a8-53d0-40ab-baf2-68738e2966ac" # Managed-AllViewerExceptHostHeader
    security_headers       = "67f7725c-6f97-4210-82d7-5512b31e9d03" # Managed-SecurityHeadersPolicy: HSTS, nosniff, X-Frame-Options, Referrer-Policy
  }
}

resource "aws_cloudfront_distribution" "wiki" {
  enabled         = true
  comment         = "${local.name}: ${local.site_host} -> ALB (Issue #8)"
  aliases         = [local.site_host]
  price_class     = "PriceClass_100" # North America and Europe edges
  http_version    = "http2and3"
  is_ipv6_enabled = false # no AAAA record before the cutover (see dns.tf)
  web_acl_id      = aws_wafv2_web_acl.edge.arn

  wait_for_deployment = true

  origin {
    origin_id   = local.origin_id
    domain_name = local.compute.origin_hostname

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
      origin_read_timeout    = 30
    }

    custom_header {
      name  = local.compute.origin_header.name
      value = local.compute.origin_header.value
    }
  }

  # Dynamic: pages, GraphQL (POST), login, uploads. Nothing cached; the viewer's cookies,
  # query strings and headers all reach Wiki.js.
  default_cache_behavior {
    target_origin_id           = local.origin_id
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = local.policy.caching_disabled
    origin_request_policy_id   = local.policy.all_viewer_except_host
    response_headers_policy_id = local.policy.security_headers
  }

  # Static: Wiki.js 2.5 serves its JS, CSS, fonts and icons from express.static at /_assets
  # with max-age 7d (server/master.js in the pinned image). Cached at the edge; no cookies.
  ordered_cache_behavior {
    path_pattern               = "/_assets/*"
    target_origin_id           = local.origin_id
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = local.policy.caching_optimized
    response_headers_policy_id = local.policy.security_headers
  }

  viewer_certificate {
    acm_certificate_arn      = local.foundation.wiki_certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  #checkov:skip=CKV_AWS_86:Access logs go to CloudWatch Logs through standard logging v2 (logs.tf), not the legacy S3 logging_config.
  #checkov:skip=CKV_AWS_310:One origin; a failover origin would be legacy, and moving traffic there is the cutover's job (#10).
  #checkov:skip=CKV_AWS_305:No default root object: / is a Wiki.js page served by the origin.
  #checkov:skip=CKV_AWS_374:Internal staff wiki for a fictional company; no geo restriction requirement.
  #checkov:skip=CKV2_AWS_32:Managed-SecurityHeadersPolicy is attached to every behavior by its fixed ID (local.policy), which the check cannot resolve.
  #checkov:skip=CKV2_AWS_47:Log4j is covered by KnownBadInputs (CKV_AWS_192 passes); the check also demands AnonymousIpList, which would block staff on VPNs.
}
