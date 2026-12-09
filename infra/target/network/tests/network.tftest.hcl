# Offline unit tests: mock provider, no AWS calls. Run with `make test`.

mock_provider "aws" {
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-82a045eb" }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.10.0.0/16" }
  }
  mock_data "aws_route_tables" {
    defaults = { ids = ["rtb-legacy1"] }
  }
  mock_resource "aws_vpc_endpoint" {
    defaults = { prefix_list_id = "pl-68a54001" }
  }
  # Subnet and route CIDRs are inputs, but the mock still needs valid values for computed ones.
  mock_resource "aws_vpc" {
    defaults = { cidr_block = "10.20.0.0/16" }
  }
}

run "dev_defaults" {
  command = apply

  assert {
    condition     = length(aws_subnet.public) == 2 && length(aws_subnet.app) == 2 && length(aws_subnet.data) == 2
    error_message = "Expected public, private-app and private-data subnets in 2 AZs."
  }

  assert {
    condition     = alltrue([for s in aws_subnet.public : !s.map_public_ip_on_launch])
    error_message = "Public subnets must not auto-assign public IPs (ALB only)."
  }

  assert {
    condition     = toset(keys(aws_vpc_endpoint.interface)) == toset(["ecr.api", "ecr.dkr", "logs", "secretsmanager"])
    error_message = "Interface endpoints must be exactly ecr.api, ecr.dkr, logs, secretsmanager."
  }

  assert {
    condition     = alltrue([for e in aws_vpc_endpoint.interface : length(e.subnet_ids) == 1 && e.private_dns_enabled])
    error_message = "Dev (endpoint_az_count = 1) must put each endpoint in a single AZ with private DNS."
  }

  assert {
    condition     = aws_vpc_endpoint.s3.vpc_endpoint_type == "Gateway" && aws_vpc_endpoint.s3.route_table_ids == toset([aws_route_table.app.id])
    error_message = "S3 must be a gateway endpoint on the app route table."
  }

  assert {
    condition     = aws_route.public_internet.route_table_id == aws_route_table.public.id
    error_message = "The only default route must be on the public route table."
  }

  assert {
    condition     = length(aws_vpc_peering_connection.legacy) == 0 && length(aws_route.legacy_to_data) == 0 && length(aws_vpc_security_group_egress_rule.dms_to_legacy) == 0
    error_message = "No peering, routes or DMS->legacy rule without a legacy VPC."
  }

  assert {
    condition     = output.legacy_peering_id == null
    error_message = "legacy_peering_id must be null when not peered."
  }
}

run "security_group_chain" {
  command = apply

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.alb_from_cloudfront.prefix_list_id == "pl-82a045eb" &&
      aws_vpc_security_group_ingress_rule.alb_from_cloudfront.from_port == 443 &&
      aws_vpc_security_group_ingress_rule.alb_from_cloudfront.cidr_ipv4 == null
    )
    error_message = "ALB ingress must be 443 from the CloudFront origin-facing prefix list only."
  }

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.app_from_alb.referenced_security_group_id == aws_security_group.alb.id &&
      aws_vpc_security_group_ingress_rule.app_from_alb.from_port == 3000
    )
    error_message = "App ingress must be 3000 from the ALB security group."
  }

  assert {
    condition = (
      toset([
        aws_vpc_security_group_ingress_rule.rds_from_app.referenced_security_group_id,
        aws_vpc_security_group_ingress_rule.rds_from_dms.referenced_security_group_id,
      ]) == toset([aws_security_group.app.id, aws_security_group.dms.id]) &&
      aws_vpc_security_group_ingress_rule.rds_from_app.from_port == 5432 &&
      aws_vpc_security_group_ingress_rule.rds_from_dms.from_port == 5432
    )
    error_message = "RDS ingress must be 5432 from the app and DMS groups only."
  }

  assert {
    condition = (
      toset([
        aws_vpc_security_group_ingress_rule.endpoints_from_app.referenced_security_group_id,
        aws_vpc_security_group_ingress_rule.endpoints_from_dms.referenced_security_group_id,
      ]) == toset([aws_security_group.app.id, aws_security_group.dms.id]) &&
      aws_vpc_security_group_ingress_rule.endpoints_from_dms.from_port == 443 &&
      aws_vpc_security_group_egress_rule.dms_to_endpoints.referenced_security_group_id == aws_security_group.endpoints.id &&
      aws_vpc_security_group_egress_rule.dms_to_endpoints.from_port == 443
    )
    error_message = "Endpoints must accept 443 from the app and DMS groups only (DMS reads its logins from Secrets Manager)."
  }

  assert {
    condition = alltrue([
      for r in [
        aws_vpc_security_group_egress_rule.alb_to_app,
        aws_vpc_security_group_egress_rule.app_to_rds,
        aws_vpc_security_group_egress_rule.app_to_endpoints,
        aws_vpc_security_group_egress_rule.app_to_s3,
        aws_vpc_security_group_egress_rule.dms_to_rds,
        aws_vpc_security_group_egress_rule.dms_to_endpoints,
      ] : r.cidr_ipv4 == null
    ])
    error_message = "No egress rule may open a CIDR (least egress, no 0.0.0.0/0)."
  }
}

run "demo_day" {
  command = apply

  variables {
    endpoint_az_count = 2
    enable_ecs_exec   = true
  }

  assert {
    condition     = alltrue([for e in aws_vpc_endpoint.interface : length(e.subnet_ids) == 2])
    error_message = "endpoint_az_count = 2 must place endpoints in both AZs."
  }

  assert {
    condition     = contains(keys(aws_vpc_endpoint.interface), "ssm") && contains(keys(aws_vpc_endpoint.interface), "ssmmessages") && length(aws_vpc_endpoint.interface) == 6
    error_message = "enable_ecs_exec must add exactly ssm and ssmmessages."
  }
}

run "legacy_peering" {
  command = apply

  variables {
    legacy_vpc_id = "vpc-legacy0001"
  }

  assert {
    condition     = aws_vpc_peering_connection.legacy[0].peer_vpc_id == "vpc-legacy0001" && aws_vpc_peering_connection.legacy[0].auto_accept
    error_message = "Peering must target the legacy VPC and auto-accept."
  }

  assert {
    condition     = aws_route.data_to_legacy[0].route_table_id == aws_route_table.data.id && aws_route.data_to_legacy[0].destination_cidr_block == "10.10.0.0/16"
    error_message = "Only the data route table routes to the legacy CIDR."
  }

  assert {
    condition     = toset([for r in aws_route.legacy_to_data : r.destination_cidr_block]) == toset(["10.20.20.0/24", "10.20.21.0/24"])
    error_message = "Legacy return routes must cover the data subnets only."
  }

  assert {
    condition = (
      aws_vpc_security_group_egress_rule.dms_to_legacy[0].cidr_ipv4 == "10.10.0.0/16" &&
      aws_vpc_security_group_egress_rule.dms_to_legacy[0].from_port == 5432
    )
    error_message = "DMS must reach legacy on 5432 only."
  }
}

run "rejects_three_endpoint_azs" {
  command = plan

  variables {
    endpoint_az_count = 3
  }

  expect_failures = [var.endpoint_az_count]
}
