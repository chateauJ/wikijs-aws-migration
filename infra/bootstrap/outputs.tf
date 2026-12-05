output "state_bucket" {
  description = "Name of the remote-state bucket; the Makefile writes it into each stack's backend.hcl."
  value       = aws_s3_bucket.state.id
}

output "region" {
  value = var.region
}
