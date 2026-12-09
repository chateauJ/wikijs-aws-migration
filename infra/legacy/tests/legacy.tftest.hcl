# Offline unit tests: mock providers, no AWS calls. Run with `make test`.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/db/test" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/wikijs-legacy-host" }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.10" }
  }
  mock_resource "aws_network_interface" {
    defaults = { private_ip = "10.10.1.10" }
  }
}

override_data {
  target = data.terraform_remote_state.foundation
  values = {
    outputs = {
      hosted_zone_id = "ZHOSTED"
      caddy_bucket   = "wikijs-aws-migration-caddy-111122223333"
    }
  }
}

run "host_hardening" {
  command = plan

  assert {
    condition     = aws_instance.host.instance_type == "t4g.small"
    error_message = "Default host must be t4g.small (the compose file pins arm64 digests)."
  }

  assert {
    condition = (
      aws_instance.host.metadata_options[0].http_tokens == "required" &&
      aws_instance.host.metadata_options[0].http_put_response_hop_limit == 1
    )
    error_message = "IMDSv2 must be required, with hop limit 1 so containers can't reach IMDS."
  }

  assert {
    condition = (
      aws_instance.host.root_block_device[0].encrypted &&
      aws_instance.host.root_block_device[0].volume_type == "gp3"
    )
    error_message = "Root volume must be encrypted gp3."
  }

  assert {
    condition     = aws_subnet.public.map_public_ip_on_launch == false
    error_message = "The host's only public address must be the Elastic IP."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.ssm_core.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    error_message = "The host needs the SSM core policy for Session Manager."
  }
}

run "security_group" {
  command = plan

  assert {
    condition = alltrue(concat(
      [for r in aws_vpc_security_group_ingress_rule.web : r.from_port != 22 && r.to_port != 22],
      [for r in aws_vpc_security_group_ingress_rule.postgres_from_dms : r.from_port != 22 && r.to_port != 22],
    ))
    error_message = "No security group rule may allow port 22."
  }

  assert {
    condition     = toset(keys(aws_vpc_security_group_ingress_rule.web)) == toset(["80", "443"])
    error_message = "Only 80 and 443 may be public."
  }

  assert {
    condition = (
      toset([for r in aws_vpc_security_group_ingress_rule.postgres_from_dms : r.cidr_ipv4]) == toset(["10.20.20.0/24", "10.20.21.0/24"]) &&
      alltrue([for r in aws_vpc_security_group_ingress_rule.postgres_from_dms : r.from_port == 5432 && r.to_port == 5432])
    )
    error_message = "Postgres must be open to the target data subnets (DMS) only."
  }

  # EC2 rejects other characters at apply time only (an apostrophe broke the first live apply).
  assert {
    condition = alltrue([for d in concat(
      [aws_security_group.host.description, aws_vpc_security_group_egress_rule.https.description],
      [for r in aws_vpc_security_group_ingress_rule.web : r.description],
      [for r in aws_vpc_security_group_ingress_rule.postgres_from_dms : r.description],
    ) : can(regex("^[a-zA-Z0-9. _:/()#,@\\[\\]+=&;{}!$*-]{0,255}$", d))])
    error_message = "Security group descriptions may only use a-zA-Z0-9. _-:/()#,@[]+=&;{}!$* (EC2)."
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.https.from_port == 443 && aws_vpc_security_group_egress_rule.https.to_port == 443
    error_message = "Egress must be HTTPS only."
  }
}

run "weighted_record" {
  command = plan

  assert {
    condition = (
      aws_route53_record.legacy.name == "wiki.chaujason.dev" &&
      aws_route53_record.legacy.type == "A" &&
      aws_route53_record.legacy.ttl == 60 &&
      aws_route53_record.legacy.set_identifier == "legacy" &&
      aws_route53_record.legacy.weighted_routing_policy[0].weight == 100 &&
      aws_route53_record.legacy.zone_id == "ZHOSTED"
    )
    error_message = "ADR-002: wiki.<domain> weighted record `legacy`, A, weight 100, TTL 60, in the imported zone."
  }
}

run "secrets" {
  command = plan

  assert {
    condition     = toset(keys(aws_secretsmanager_secret.db)) == toset(["wikijs", "dms"])
    error_message = "Expected the wikijs and dms logins."
  }

  assert {
    condition     = alltrue([for s in aws_secretsmanager_secret.db : s.recovery_window_in_days == 0])
    error_message = "Secrets need recovery_window_in_days = 0, or the names collide on rebuild."
  }
}

run "host_permissions" {
  command = plan

  assert {
    condition = (
      tolist(data.aws_iam_policy_document.host.statement[2].resources)[0] == "arn:aws:s3:::wikijs-aws-migration-caddy-111122223333/caddy/*" &&
      toset(data.aws_iam_policy_document.host.statement[2].actions) == toset(["s3:GetObject", "s3:PutObject"])
    )
    error_message = "The host may only read and write the caddy/ prefix of the foundation bucket."
  }

  assert {
    condition     = toset(data.aws_iam_policy_document.host.statement[0].actions) == toset(["secretsmanager:GetSecretValue"])
    error_message = "The host may only read its DB logins from Secrets Manager."
  }
}

run "wiki_admin_secret" {
  command = apply # the host policy is built from secret ARNs, known only after (mock) apply

  override_resource {
    target = aws_secretsmanager_secret.wiki_admin
    values = { arn = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/wiki/admin-test" }
  }

  assert {
    condition = (
      aws_secretsmanager_secret.wiki_admin.name == "wikijs-legacy/wiki/admin" &&
      aws_secretsmanager_secret.wiki_admin.recovery_window_in_days == 0 &&
      aws_secretsmanager_secret_version.wiki_admin.secret_string_wo_version == 1
    )
    error_message = "The admin login is a write-only secret that can be recreated next session."
  }

  assert {
    condition     = output.admin_secret_arn == aws_secretsmanager_secret.wiki_admin.arn
    error_message = "`make seed` finds the admin login through the admin_secret_arn output."
  }

  assert {
    condition     = !contains(tolist(data.aws_iam_policy_document.host.statement[0].resources), aws_secretsmanager_secret.wiki_admin.arn)
    error_message = "The host has no use for the Wiki.js admin login and must not be able to read it."
  }
}

run "postgres_config" {
  command = apply # the user data embeds secret ARNs, known only after (mock) apply

  assert {
    condition     = strcontains(local.user_data, "wal_level=logical") && strcontains(local.user_data, "max_replication_slots=10")
    error_message = "Legacy Postgres needs logical decoding for DMS CDC."
  }

  assert {
    condition = alltrue([for cidr in ["10.20.20.0/24", "10.20.21.0/24"] :
      strcontains(local.pg_hba, "hostssl replication  dms     ${cidr}") && strcontains(local.pg_hba, "hostssl wiki         dms     ${cidr}")
    ])
    error_message = "pg_hba must admit dms over TLS (data and replication) from each DMS subnet."
  }

  assert {
    condition     = length(regexall("(?m)^host +[a-z]+ +dms", local.pg_hba)) == 0
    error_message = "dms must never be admitted without TLS."
  }
}

run "acme_staging_by_default" {
  command = apply # the user data embeds secret ARNs, known only after (mock) apply

  assert {
    condition     = strcontains(local.user_data, "ACME_CA=https://acme-staging-v02.api.letsencrypt.org/directory")
    error_message = "Dev sessions must use the Let's Encrypt staging CA."
  }
}

run "acme_production" {
  command = apply # the user data embeds secret ARNs, known only after (mock) apply

  variables {
    acme_ca = "production"
  }

  assert {
    condition     = strcontains(local.user_data, "ACME_CA=https://acme-v02.api.letsencrypt.org/directory")
    error_message = "acme_ca=production must use the Let's Encrypt production CA."
  }
}

run "rejects_x86_instance" {
  command = plan

  variables {
    instance_type = "t3.small"
  }

  expect_failures = [var.instance_type]
}
