# The replication instance, in the private-data subnets with the `wikijs-dms` SG from the
# network layer (egress only: RDS:5432, and legacy:5432 over the peering link). DMS creates
# its ENIs through `dms-vpc-role`, which lives in the foundation (DMS looks it up by name).

resource "aws_dms_replication_subnet_group" "main" {
  replication_subnet_group_id          = local.name
  replication_subnet_group_description = "Wiki.js DMS: private-data subnets"
  subnet_ids                           = local.network.data_subnet_ids
}

resource "aws_dms_replication_instance" "main" {
  replication_instance_id    = local.name
  replication_instance_class = var.instance_class
  engine_version             = var.engine_version
  allocated_storage          = var.allocated_storage

  replication_subnet_group_id = aws_dms_replication_subnet_group.main.id
  vpc_security_group_ids      = [local.network.security_group_ids.dms]
  publicly_accessible         = false
  multi_az                    = false # a one-off migration; the task restarts from a fresh full load
  network_type                = "IPV4"

  auto_minor_version_upgrade = true
  apply_immediately          = true

  #checkov:skip=CKV_AWS_212:AWS managed aws/dms key (ADR-001 footnote 1).
}

# Task logs. DMS names the group after the instance and can't be told another name; creating
# it here sets the retention and the tags, and `make down` deletes it (DMS would leave an
# untagged group behind). DMS writes through `dms-cloudwatch-logs-role` (foundation).
resource "aws_cloudwatch_log_group" "tasks" {
  name              = "dms-tasks-${aws_dms_replication_instance.main.replication_instance_id}"
  retention_in_days = 7

  #checkov:skip=CKV_AWS_158:AWS managed encryption (ADR-001 footnote 1).
  #checkov:skip=CKV_AWS_338:Dev logs; 7 days is enough and the layer is destroyed per session.
}
