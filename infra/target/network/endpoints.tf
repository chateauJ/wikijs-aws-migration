# Private egress without NAT (ADR-001). Fargate pulls images through ecr.api + ecr.dkr
# (layers come from S3 via the free gateway endpoint), ships logs to CloudWatch Logs and
# reads DB credentials from Secrets Manager.

locals {
  interface_services = concat(
    ["ecr.api", "ecr.dkr", "logs", "secretsmanager"],
    var.enable_ecs_exec ? ["ssm", "ssmmessages"] : [],
  )

  # Interface endpoint ENIs go in the first endpoint_az_count app subnets. Tasks in the
  # other AZ still reach them (cross-AZ), which is fine for dev.
  endpoint_subnet_ids = [for az in slice(var.azs, 0, var.endpoint_az_count) : aws_subnet.app[az].id]
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.app.id]

  tags = { Name = "${local.name}-s3" }
}

resource "aws_vpc_endpoint" "interface" {
  for_each = toset(local.interface_services)

  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = local.endpoint_subnet_ids
  security_group_ids  = [aws_security_group.endpoints.id]

  tags = { Name = "${local.name}-${each.key}" }
}
