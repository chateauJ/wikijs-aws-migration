# Legacy "on-prem" environment (ADR-001, Issue #3): one EC2 host running docker-compose
# (Wiki.js, Postgres 16, Caddy) in a deliberately simple VPC with a single public subnet.
# It plays the box being migrated, and is the DMS source over peering (#9). Destroyed by
# `make down`; Caddy's certificates survive in the foundation's caddy bucket.

data "aws_caller_identity" "current" {}

locals {
  state_bucket = "wikijs-aws-migration-tfstate-${data.aws_caller_identity.current.account_id}"
}

data "terraform_remote_state" "foundation" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "foundation/terraform.tfstate", region = var.region }
}

locals {
  foundation = data.terraform_remote_state.foundation.outputs
  site_host  = "wiki.${var.domain}"
}

resource "aws_vpc" "legacy" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = local.name }

  #checkov:skip=CKV2_AWS_11:Flow logs are out of scope for the stand-in on-prem network (#3).
}

# Strip every rule from the default security group so nothing can use it by accident.
resource "aws_default_security_group" "legacy" {
  vpc_id = aws_vpc.legacy.id
  tags   = { Name = "${local.name}-default-unused" }
}

resource "aws_internet_gateway" "legacy" {
  vpc_id = aws_vpc.legacy.id
  tags   = { Name = local.name }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.legacy.id
  availability_zone       = var.az
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 1)
  map_public_ip_on_launch = false # the host's only public address is the Elastic IP

  tags = { Name = "${local.name}-public", tier = "public" }
}

# infra/target/network adds the return routes to the DMS subnets to every route table here.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.legacy.id
  tags   = { Name = "${local.name}-public" }
}

resource "aws_route" "internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.legacy.id
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Host SG: the public site (80 for ACME HTTP-01 and the redirect, 443), Postgres for DMS only,
# HTTPS out (packages, images, Let's Encrypt, SSM, S3, Secrets Manager). No 22: SSM only.
resource "aws_security_group" "host" {
  name        = "${local.name}-host"
  description = "Legacy Wiki.js host: web from anywhere, Postgres from DMS, no SSH"
  vpc_id      = aws_vpc.legacy.id
  tags        = { Name = "${local.name}-host" }
}

resource "aws_vpc_security_group_ingress_rule" "web" {
  for_each = toset(["80", "443"])

  security_group_id = aws_security_group.host.id
  description       = "Public site via Caddy (port ${each.key})"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
  cidr_ipv4         = "0.0.0.0/0"

  #checkov:skip=CKV_AWS_260:The legacy site is public on 80 (ACME HTTP-01, redirect to 443) by design.
}

resource "aws_vpc_security_group_ingress_rule" "postgres_from_dms" {
  for_each = toset(var.target_data_cidrs)

  security_group_id = aws_security_group.host.id
  description       = "PostgreSQL from the target DMS subnets over peering (#9)"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.host.id
  description       = "HTTPS out: packages, images, Lets Encrypt ACME, SSM, S3, Secrets Manager"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}
