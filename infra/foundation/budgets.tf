# The $50 account-wide alert already exists outside Terraform ("My Monthly Cost
# Budget"); `make foundation-up` checks that it is still there.
#
# This budget tracks VPC endpoint spend only (ADR-001: <= $5/month). It filters on
# BOTH the project tag and the endpoint usage types; a $5 budget on the whole
# project tag would always fire, since the W1 total is about $8-9.
#
# The tag filter matches nothing until the `project` cost allocation tag is
# activated in Billing (see README), which takes up to 24 hours.
locals {
  region_usage_prefix = {
    "us-west-2" = "USW2"
    "us-east-1" = "USE1"
  }[var.region]
}

resource "aws_budgets_budget" "vpc_endpoints" {
  name         = "wikijs-aws-migration-vpc-endpoints"
  budget_type  = "COST"
  limit_amount = tostring(var.endpoint_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "TagKeyValue"
    values = ["user:project$wikijs-aws-migration"]
  }

  cost_filter {
    name = "UsageType"
    values = [
      "${local.region_usage_prefix}-VpcEndpoint-Hours",
      "${local.region_usage_prefix}-VpcEndpoint-Bytes",
    ]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email]
    subscriber_sns_topic_arns  = [aws_sns_topic.alerts.arn]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
    subscriber_sns_topic_arns  = [aws_sns_topic.alerts.arn]
  }

  depends_on = [aws_sns_topic_policy.alerts]
}
