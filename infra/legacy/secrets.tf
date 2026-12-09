# Legacy Postgres logins. Terraform writes generated passwords as write-only values, so they
# never enter state or the plan; the host reads them at boot with its instance role.
#   wikijs: the app user (and, as on many self-hosted installs, the instance superuser)
#   dms:    the DMS source user (#9): LOGIN REPLICATION + pg_read_all_data
locals {
  db_logins = toset(["wikijs", "dms"])
}

ephemeral "random_password" "db" {
  for_each = local.db_logins

  length  = 32
  special = false # alphanumeric: safe in .env files, connection URLs and SQL literals
}

resource "aws_secretsmanager_secret" "db" {
  for_each = local.db_logins

  name        = "${local.name}/db/${each.key}"
  description = "Legacy Postgres login ${each.key} ({username, password}); written by Terraform as a write-only value."

  # The layer is destroyed and rebuilt every session; a recovery window would make the
  # name collide on the next `make legacy-up`.
  recovery_window_in_days = 0

  #checkov:skip=CKV_AWS_149:AWS managed aws/secretsmanager key (ADR-001 footnote 1).
  #checkov:skip=CKV2_AWS_57:Rotation is out of scope: the secret lives for one session.
}

resource "aws_secretsmanager_secret_version" "db" {
  for_each = local.db_logins

  secret_id = aws_secretsmanager_secret.db[each.key].id
  # The DMS source endpoint (#9) reads its whole connection from the secret, so the dms one
  # also carries the host's private IP (reached over peering) and the port.
  secret_string_wo = jsonencode(merge(
    { username = each.key, password = ephemeral.random_password.db[each.key].result },
    each.key == "dms" ? { host = aws_network_interface.host.private_ip, port = 5432 } : {},
  ))
  secret_string_wo_version = 1
}
