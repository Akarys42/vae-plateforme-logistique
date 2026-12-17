output "state_bucket" {
  description = "Terraform state S3 bucket, to pass as -backend-config=\"bucket=...\"."
  value       = aws_s3_bucket.state.bucket
}

output "pipeline_roles" {
  description = "Role ARNs to use as role-to-assume in GitHub Actions workflows."
  value       = { for name, role in aws_iam_role.pipeline : name => role.arn }
}

output "dns_zone_id" {
  description = "Route 53 hosted zone ID of the domain."
  value       = data.aws_route53_zone.domain.zone_id
}

output "ses_domain_verified" {
  description = "True once SES has validated the DKIM records (can take up to 72 hours)."
  value       = aws_sesv2_email_identity.domain.verified_for_sending_status
}

output "ecr_repositories" {
  description = "URLs of the container image repositories."
  value       = { for name, repo in aws_ecr_repository.app : name => repo.repository_url }
}

output "github_environments" {
  description = "GitHub environments the pipeline roles trust (created by scripts/setup-github.sh)."
  value       = concat(var.environments, [for e in var.environments : "${e}-infra"])
}

# Read by scripts/init-vault.sh (make vault-init), which stores them in Ansible Vault.
output "alert_smtp" {
  description = "SES SMTP settings of Alertmanager: endpoint, sender, recipient and credentials."
  sensitive   = true
  value = {
    smarthost = "email-smtp.${var.region}.amazonaws.com:587"
    from      = local.alert_sender
    to        = var.alert_email
    username  = aws_iam_access_key.alert_smtp.id
    password  = aws_iam_access_key.alert_smtp.ses_smtp_password_v4
  }
}
