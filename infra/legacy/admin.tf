# The legacy site's Wiki.js administrator (#4). `make seed`, run from the laptop at the end of
# `make legacy-up`, reads it, finishes the setup wizard with it on the freshly built host, then
# logs in with it to load the seed pages. The host never reads it (not in its policy). The DMS
# migration (#9) copies the users table, so the same login works on the target afterwards.
locals {
  wiki_admin_email = "admin@techhealth.example" # synthetic (CLAUDE.md)
}

ephemeral "random_password" "wiki_admin" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "wiki_admin" {
  name        = "${local.name}/wiki/admin"
  description = "Legacy Wiki.js administrator ({username, password}); written by Terraform as a write-only value."

  # Destroyed and rebuilt every session, like the DB logins (secrets.tf).
  recovery_window_in_days = 0

  #checkov:skip=CKV_AWS_149:AWS managed aws/secretsmanager key (ADR-001 footnote 1).
  #checkov:skip=CKV2_AWS_57:Rotation is out of scope: the secret lives for one session.
}

resource "aws_secretsmanager_secret_version" "wiki_admin" {
  secret_id                = aws_secretsmanager_secret.wiki_admin.id
  secret_string_wo         = jsonencode({ username = local.wiki_admin_email, password = ephemeral.random_password.wiki_admin.result })
  secret_string_wo_version = 1
}
