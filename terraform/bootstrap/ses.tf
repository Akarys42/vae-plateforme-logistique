# Amazon SES sends Alertmanager alerts (BF9).

data "aws_route53_zone" "domain" {
  name         = var.domain
  private_zone = false
}

resource "aws_sesv2_email_identity" "domain" {
  email_identity = var.domain

  dkim_signing_attributes {
    next_signing_key_length = "RSA_2048_BIT"
  }
}

# Three DKIM CNAME records: SES verifies the domain as soon as they are published.
resource "aws_route53_record" "dkim" {
  count = 3

  zone_id = data.aws_route53_zone.domain.zone_id
  name    = "${aws_sesv2_email_identity.domain.dkim_signing_attributes[0].tokens[count.index]}._domainkey.${var.domain}"
  type    = "CNAME"
  ttl     = 1800
  records = ["${aws_sesv2_email_identity.domain.dkim_signing_attributes[0].tokens[count.index]}.dkim.amazonses.com"]
}

# Monitoring-only DMARC policy: no impact on deliverability, but messages spoofing the
# domain get reported.
resource "aws_route53_record" "dmarc" {
  zone_id = data.aws_route53_zone.domain.zone_id
  name    = "_dmarc.${var.domain}"
  type    = "TXT"
  ttl     = 3600
  records = ["v=DMARC1; p=none;"]
}

# Alert recipient address: SES sends a confirmation link to it.
resource "aws_sesv2_email_identity" "alert_recipient" {
  email_identity = var.alert_email
}

# --- SMTP credentials of Alertmanager --------------------------------------
# Alertmanager only speaks SMTP: SES needs an IAM user whose access key, converted by
# AWS into an SMTP password, is the only long-lived key of the project. It is limited
# to sending one kind of message: from the alert address of the domain, to the alert
# recipient only. scripts/init-vault.sh copies it into the Ansible Vault of each
# environment. Rotation: terraform apply -replace=aws_iam_access_key.alert_smtp, then
# make vault-init ENV=<env> and make config ENV=<env>.

locals {
  alert_sender = "alerts@${var.domain}"
}

resource "aws_iam_user" "alert_smtp" {
  name = "${var.project}-alert-smtp"
  path = "/smtp/"
}

data "aws_iam_policy_document" "alert_smtp" {
  statement {
    sid       = "SendAlertsOnly"
    actions   = ["ses:SendRawEmail"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "ses:FromAddress"
      values   = [local.alert_sender]
    }

    condition {
      test     = "ForAllValues:StringEquals"
      variable = "ses:Recipients"
      values   = [var.alert_email]
    }
  }
}

resource "aws_iam_user_policy" "alert_smtp" {
  name   = "send-alerts"
  user   = aws_iam_user.alert_smtp.name
  policy = data.aws_iam_policy_document.alert_smtp.json
}

resource "aws_iam_access_key" "alert_smtp" {
  user = aws_iam_user.alert_smtp.name
}
