# The legacy host: Amazon Linux 2023 (arm64), IMDSv2 only, encrypted gp3, no key pair.
# Admin access is SSM Session Manager only. The user data installs docker + compose, writes
# legacy/ to /opt/legacy, fetches the DB passwords from Secrets Manager and starts the stack.

data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

locals {
  acme_directory = {
    staging    = "https://acme-staging-v02.api.letsencrypt.org/directory"
    production = "https://acme-v02.api.letsencrypt.org/directory"
  }

  # Wiki.js reaches Postgres over the compose network; DMS over peering, TLS only.
  pg_hba = join("\n", concat(
    [
      "# TYPE  DATABASE     USER    ADDRESS          METHOD",
      "local   all          all                      trust",
      "host    wiki         wikijs  172.28.0.0/24    scram-sha-256",
    ],
    flatten([for cidr in var.target_data_cidrs : [
      "hostssl wiki         dms     ${cidr}    scram-sha-256",
      "hostssl replication  dms     ${cidr}    scram-sha-256",
    ]]),
  ))

  user_data = templatefile("${path.module}/user-data.sh.tftpl", {
    region          = var.region
    site_host       = local.site_host
    acme_ca         = local.acme_directory[var.acme_ca]
    caddy_bucket    = local.foundation.caddy_bucket
    wikijs_secret   = aws_secretsmanager_secret.db["wikijs"].arn
    dms_secret      = aws_secretsmanager_secret.db["dms"].arn
    compose_version = var.compose_version
    compose_sha256  = var.compose_sha256
    compose_file    = file("${path.module}/../../legacy/docker-compose.yml")
    caddyfile       = file("${path.module}/../../legacy/Caddyfile")
    initdb_dms      = file("${path.module}/../../legacy/initdb/20-dms-user.sh")
    pg_hba          = local.pg_hba
  })
}

# --- IAM ---------------------------------------------------------------------

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "host" {
  name               = "${local.name}-host"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.host.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "host" {
  statement {
    sid       = "ReadDbLogins"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [for s in aws_secretsmanager_secret.db : s.arn]
  }

  statement {
    sid       = "ListCaddyPrefix"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.foundation.caddy_bucket}"]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["caddy/", "caddy/*"]
    }
  }

  statement {
    sid       = "SyncCaddyData"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["arn:aws:s3:::${local.foundation.caddy_bucket}/caddy/*"]
  }
}

resource "aws_iam_role_policy" "host" {
  name   = "${local.name}-host"
  role   = aws_iam_role.host.id
  policy = data.aws_iam_policy_document.host.json
}

resource "aws_iam_instance_profile" "host" {
  name = "${local.name}-host"
  role = aws_iam_role.host.name
}

# --- Network interface + Elastic IP ------------------------------------------
# The EIP is attached to the ENI before the instance exists, so the host has egress from its
# first boot. The record in dns.tf points at it.

resource "aws_network_interface" "host" {
  subnet_id       = aws_subnet.public.id
  security_groups = [aws_security_group.host.id]
  tags            = { Name = "${local.name}-host" }
}

resource "aws_eip" "host" {
  domain            = "vpc"
  network_interface = aws_network_interface.host.id
  tags              = { Name = "${local.name}-host" }

  depends_on = [aws_internet_gateway.legacy]
}

# --- Instance ----------------------------------------------------------------

resource "aws_instance" "host" {
  ami                  = data.aws_ssm_parameter.al2023_arm64.value
  instance_type        = var.instance_type
  iam_instance_profile = aws_iam_instance_profile.host.name
  user_data_base64     = base64gzip(local.user_data)
  ebs_optimized        = true
  monitoring           = false

  user_data_replace_on_change = true

  primary_network_interface {
    network_interface_id = aws_network_interface.host.id
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1          # containers can't reach IMDS
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true # aws/ebs key (ADR-001 footnote 1)
    delete_on_termination = true
  }

  tags = { Name = "${local.name}-host" }

  # A newer AL2023 AMI must not replace the host mid-session.
  lifecycle {
    ignore_changes = [ami]
  }

  # Destroy order: the instance goes first and its shutdown pushes Caddy's data dir to S3
  # (caddy-certs.service), so the egress path and permissions it needs must still exist.
  depends_on = [
    aws_eip.host,
    aws_route.internet,
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.https,
    aws_iam_role_policy.host,
    aws_iam_role_policy_attachment.ssm_core,
    aws_secretsmanager_secret_version.db, # read at boot
  ]

  #checkov:skip=CKV_AWS_126:Detailed monitoring costs extra; basic metrics suffice for the stand-in host.
}
