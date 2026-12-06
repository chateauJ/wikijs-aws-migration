# CI plan role for GitHub Actions (Issue #2). Read-only: applies stay local and manual.
#
# The GitHub OIDC provider is account-wide (one per URL) and already exists, owned by
# another project's stack, so it is looked up rather than created or managed here.
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

data "aws_iam_policy_document" "github_plan_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Pull-request runs of this repo only: no branch, tag or environment subjects.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_oidc_repo_subject}:pull_request"]
    }
  }
}

resource "aws_iam_role" "github_plan" {
  name                 = "wikijs-github-plan"
  description          = "Read-only role assumed by PR workflows to run terraform plan."
  assume_role_policy   = data.aws_iam_policy_document.github_plan_assume.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "github_plan_read_only" {
  role       = aws_iam_role.github_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}
