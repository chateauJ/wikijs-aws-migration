# Least-privilege chain (ADR-001): CloudFront -> ALB:443 -> Fargate:3000 -> RDS:5432,
# DMS -> RDS:5432 and DMS -> legacy:5432. Terraform strips AWS's default allow-all egress
# from each group, so only the rules below exist. Rules are separate resources so groups
# can reference each other without cycles. The groups are attached in later layers.

data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "ALB: HTTPS from CloudFront origin-facing IPs only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-alb" }

  #checkov:skip=CKV2_AWS_5:Attached to the ALB in infra/target/compute (Issue #7).
}

resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "Fargate Wiki.js tasks"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-app" }

  #checkov:skip=CKV2_AWS_5:Attached to the ECS service in infra/target/compute (Issue #7).
}

resource "aws_security_group" "rds" {
  name        = "${local.name}-rds"
  description = "RDS PostgreSQL"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-rds" }

  #checkov:skip=CKV2_AWS_5:Attached to the DB instance in infra/target/data (Issue #6).
}

resource "aws_security_group" "dms" {
  name        = "${local.name}-dms"
  description = "DMS replication instance"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-dms" }

  #checkov:skip=CKV2_AWS_5:Attached to the replication instance in infra/target/dms (Issue #9).
}

resource "aws_security_group" "endpoints" {
  name        = "${local.name}-endpoints"
  description = "Interface VPC endpoints"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-endpoints" }
}

# ALB
resource "aws_vpc_security_group_ingress_rule" "alb_from_cloudfront" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from CloudFront origin-facing prefix list"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront.id
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Wiki.js on the Fargate tasks"
  ip_protocol                  = "tcp"
  from_port                    = 3000
  to_port                      = 3000
  referenced_security_group_id = aws_security_group.app.id
}

# App (Fargate)
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "Wiki.js from the ALB"
  ip_protocol                  = "tcp"
  from_port                    = 3000
  to_port                      = 3000
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_egress_rule" "app_to_rds" {
  security_group_id            = aws_security_group.app.id
  description                  = "PostgreSQL on RDS"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.rds.id
}

resource "aws_vpc_security_group_egress_rule" "app_to_endpoints" {
  security_group_id            = aws_security_group.app.id
  description                  = "HTTPS to interface VPC endpoints"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.endpoints.id
}

resource "aws_vpc_security_group_egress_rule" "app_to_s3" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS to S3 via the gateway endpoint (ECR image layers)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
}

# RDS: no egress rules (responses to inbound connections are allowed statefully).
resource "aws_vpc_security_group_ingress_rule" "rds_from_app" {
  security_group_id            = aws_security_group.rds.id
  description                  = "PostgreSQL from Fargate tasks"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.app.id
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_dms" {
  security_group_id            = aws_security_group.rds.id
  description                  = "PostgreSQL from DMS (target endpoint)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.dms.id
}

# DMS
resource "aws_vpc_security_group_egress_rule" "dms_to_rds" {
  security_group_id            = aws_security_group.dms.id
  description                  = "PostgreSQL on RDS (target endpoint)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.rds.id
}

resource "aws_vpc_security_group_egress_rule" "dms_to_legacy" {
  count = local.peer_legacy ? 1 : 0

  security_group_id = aws_security_group.dms.id
  description       = "PostgreSQL on the legacy host over peering (source endpoint)"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  cidr_ipv4         = data.aws_vpc.legacy[0].cidr_block
}

# DMS reads its endpoint logins from Secrets Manager and writes task logs to CloudWatch Logs,
# both through the interface endpoints (no NAT), like the Fargate tasks (#9).
resource "aws_vpc_security_group_egress_rule" "dms_to_endpoints" {
  security_group_id            = aws_security_group.dms.id
  description                  = "HTTPS to interface VPC endpoints (Secrets Manager, CloudWatch Logs)"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.endpoints.id
}

# Interface endpoints
resource "aws_vpc_security_group_ingress_rule" "endpoints_from_app" {
  security_group_id            = aws_security_group.endpoints.id
  description                  = "HTTPS from Fargate tasks"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.app.id
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_from_dms" {
  security_group_id            = aws_security_group.endpoints.id
  description                  = "HTTPS from the DMS replication instance"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.dms.id
}
