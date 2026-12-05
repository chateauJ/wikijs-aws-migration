# Not KMS-encrypted on purpose: AWS Budgets and CloudWatch alarms cannot publish
# to a topic encrypted with the AWS managed aws/sns key, and ADR-001 rules out
# customer-managed keys. Alert messages carry no sensitive data.
resource "aws_sns_topic" "alerts" {
  name = "wikijs-alerts"
}

data "aws_iam_policy_document" "alerts" {
  statement {
    sid = "AllowAccountOwner"
    # SNS topic policies reject "sns:*"; this is the AWS default topic policy's list.
    actions = [
      "sns:GetTopicAttributes",
      "sns:SetTopicAttributes",
      "sns:AddPermission",
      "sns:RemovePermission",
      "sns:DeleteTopic",
      "sns:Subscribe",
      "sns:ListSubscriptionsByTopic",
      "sns:Publish",
    ]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid       = "AllowServicePublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com", "cloudwatch.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts.json
}

# Must be confirmed from the inbox before alerts are delivered.
resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}
