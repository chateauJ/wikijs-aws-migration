# Legacy VPC <-> target VPC peering, standing in for a site-to-site VPN (ADR-001). DMS in the
# private-data subnets reads legacy Postgres over it. Skipped until a legacy VPC exists.

locals {
  peer_legacy = var.legacy_vpc_id != ""
}

data "aws_vpc" "legacy" {
  count = local.peer_legacy ? 1 : 0
  id    = var.legacy_vpc_id
}

data "aws_route_tables" "legacy" {
  count  = local.peer_legacy ? 1 : 0
  vpc_id = var.legacy_vpc_id
}

resource "aws_vpc_peering_connection" "legacy" {
  count = local.peer_legacy ? 1 : 0

  vpc_id      = aws_vpc.main.id
  peer_vpc_id = var.legacy_vpc_id
  auto_accept = true # same account and region

  tags = { Name = "${local.name}-target-to-legacy" }
}

# Target side: only the data tier (DMS) gets a route to legacy.
resource "aws_route" "data_to_legacy" {
  count = local.peer_legacy ? 1 : 0

  route_table_id            = aws_route_table.data.id
  destination_cidr_block    = data.aws_vpc.legacy[0].cidr_block
  vpc_peering_connection_id = aws_vpc_peering_connection.legacy[0].id
}

# Legacy side: return routes to the data subnets only, in every legacy route table.
resource "aws_route" "legacy_to_data" {
  for_each = local.peer_legacy ? {
    for pair in setproduct(data.aws_route_tables.legacy[0].ids, var.azs) :
    "${pair[0]}/${pair[1]}" => { route_table_id = pair[0], cidr = aws_subnet.data[pair[1]].cidr_block }
  } : {}

  route_table_id            = each.value.route_table_id
  destination_cidr_block    = each.value.cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.legacy[0].id
}
