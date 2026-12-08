# Origin for CloudFront (#8): internet-facing so CloudFront can reach it, but the wikijs-alb
# SG admits only CloudFront's origin-facing prefix list on 443, and the listener forwards
# only requests that carry the secret origin header. Everything else gets a 403.

# CloudFront (#8) sends this as a custom origin header. It's in this layer's state (and will
# be in #8's CloudFront config either way); it is not a credential, just proof of the path.
resource "random_password" "origin_header" {
  length  = 40
  special = false
}

locals {
  origin_header_name = "X-Origin-Verify"
}

resource "aws_lb" "main" {
  name                       = local.name
  load_balancer_type         = "application"
  internal                   = false
  subnets                    = local.network.public_subnet_ids
  security_groups            = [local.network.security_group_ids.alb]
  drop_invalid_header_fields = true
  enable_deletion_protection = false # destroyed every session by `make down`

  #checkov:skip=CKV_AWS_150:Destroyed every session by `make down`; deletion protection would block that.
  #checkov:skip=CKV_AWS_91:Access logs need a log bucket; CloudFront logs (#8) and target-group metrics cover dev.
  #checkov:skip=CKV2_AWS_28:WAF is attached to CloudFront (#8), the only path to this ALB.
}

resource "aws_lb_target_group" "wikijs" {
  name                 = local.name
  port                 = local.container_port
  protocol             = "HTTP" # TLS ends at the ALB; ALB -> task stays inside the VPC
  target_type          = "ip"
  vpc_id               = local.network.vpc_id
  deregistration_delay = 30 # quicker task replacement and `make down`

  health_check {
    # Verified for 2.5.315 (spike): 200 {"ok":true} when the DB pool works, 503 when it
    # doesn't. It also returns 200 in setup mode on an empty DB (accepted, see the spike notes).
    path                = "/healthz"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  #checkov:skip=CKV_AWS_378:TLS terminates at the ALB; the hop to the task is inside the VPC, SG to SG.
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = local.foundation.origin_certificate_arn

  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Forbidden"
      status_code  = "403"
    }
  }
}

resource "aws_lb_listener_rule" "from_cloudfront" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  condition {
    http_header {
      http_header_name = local.origin_header_name
      values           = [random_password.origin_header.result]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.wikijs.arn
  }
}

# CloudFront's origin name (ADR-001); the regional ACM cert in foundation covers it.
resource "aws_route53_record" "origin" {
  zone_id = local.foundation.hosted_zone_id
  name    = local.origin_hostname
  type    = "A"

  alias {
    name                   = aws_lb.main.dns_name
    zone_id                = aws_lb.main.zone_id
    evaluate_target_health = true
  }
}
