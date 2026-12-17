# Amazon Cognito: sign-in to the monitoring web interfaces (phase 7, SEC2, SEC5).
# One user pool for every environment, kept in the foundation: free (Lite plan, 10,000
# monthly active users free with no time limit), and the accounts and MFA devices survive
# "make down". Each environment gets its own app clients, read by "make vault-init":
#   grafana        Grafana signs in by itself (auth.generic_oauth), roles from the groups;
#   prometheus     oauth2-proxy in front of Prometheus (no sign-in of its own);
#   alertmanager   oauth2-proxy in front of Alertmanager (no sign-in of its own).
# Group "admins": Grafana Admin, Prometheus, Alertmanager (silences).
# Group "viewers": Grafana Viewer and Prometheus, no Alertmanager.

variable "monitoring_users" {
  description = "Monitoring accounts: e-mail address => group (admins or viewers). Cognito e-mails a temporary password; TOTP MFA is set up at the first sign-in."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for group in values(var.monitoring_users) : contains(["admins", "viewers"], group)])
    error_message = "Each monitoring user belongs to \"admins\" or \"viewers\"."
  }
}

locals {
  # Public domain of the monitoring interfaces of each environment: same names as
  # monitoringHosts in helm/platform/environments/<env>.yaml.
  monitoring_domains = {
    preprod = "preprod.${var.domain}"
    prod    = var.domain
  }

  # Redirect address of each client after sign-in.
  monitoring_callbacks = {
    grafana      = "/login/generic_oauth"
    prometheus   = "/oauth2/callback"
    alertmanager = "/oauth2/callback"
  }

  monitoring_clients = merge([
    for env, domain in local.monitoring_domains : {
      for app, path in local.monitoring_callbacks : "${env}-${app}" => {
        env  = env
        app  = app
        host = "${app}.${domain}"
        path = path
      }
    }
  ]...)

  monitoring_groups = {
    admins  = "Grafana Admin, Prometheus and Alertmanager"
    viewers = "Grafana Viewer and Prometheus"
  }
}

resource "aws_cognito_user_pool" "monitoring" {
  name           = "${var.project}-monitoring"
  user_pool_tier = "LITE"

  # Accounts are created by Terraform only: no self sign-up.
  admin_create_user_config {
    allow_admin_create_user_only = true
  }

  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]

  # TOTP application required (no SMS: paid and weaker).
  mfa_configuration = "ON"
  software_token_mfa_configuration {
    enabled = true
  }

  password_policy {
    minimum_length                   = 14
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = false
    temporary_password_validity_days = 7
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  # Foundation resource: never deleted by mistake with the accounts it holds.
  deletion_protection = "ACTIVE"
}

# Hosted sign-in page: https://<prefix>.auth.<region>.amazoncognito.com (free, no
# certificate to manage).
resource "aws_cognito_user_pool_domain" "monitoring" {
  domain       = "${var.project}-monitoring"
  user_pool_id = aws_cognito_user_pool.monitoring.id
}

resource "aws_cognito_user_group" "monitoring" {
  for_each = local.monitoring_groups

  name         = each.key
  description  = each.value
  user_pool_id = aws_cognito_user_pool.monitoring.id
}

resource "aws_cognito_user_pool_client" "monitoring" {
  for_each = local.monitoring_clients

  name            = each.key
  user_pool_id    = aws_cognito_user_pool.monitoring.id
  generate_secret = true

  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "email", "profile"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = ["https://${each.value.host}${each.value.path}"]
  logout_urls                          = ["https://${each.value.host}/"]

  # Short sessions: one working day at most without signing in again.
  id_token_validity      = 1
  access_token_validity  = 1
  refresh_token_validity = 12
  token_validity_units {
    id_token      = "hours"
    access_token  = "hours"
    refresh_token = "hours"
  }

  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true
}

resource "aws_cognito_user" "monitoring" {
  for_each = var.monitoring_users

  user_pool_id             = aws_cognito_user_pool.monitoring.id
  username                 = each.key
  desired_delivery_mediums = ["EMAIL"]

  attributes = {
    email          = each.key
    email_verified = "true"
  }
}

resource "aws_cognito_user_in_group" "monitoring" {
  for_each = var.monitoring_users

  user_pool_id = aws_cognito_user_pool.monitoring.id
  group_name   = aws_cognito_user_group.monitoring[each.value].name
  username     = aws_cognito_user.monitoring[each.key].username
}

# Read by scripts/init-vault.sh (make vault-init ENV=...): copied into the vault of the
# environment, never displayed.
output "monitoring_oidc" {
  description = "OIDC settings of the monitoring interfaces, per environment."
  sensitive   = true
  value = {
    for env in keys(local.monitoring_domains) : env => {
      issuer       = "https://${aws_cognito_user_pool.monitoring.endpoint}"
      sign_in_base = "https://${aws_cognito_user_pool_domain.monitoring.domain}.auth.${var.region}.amazoncognito.com"
      clients = {
        for app in keys(local.monitoring_callbacks) : app => {
          id     = aws_cognito_user_pool_client.monitoring["${env}-${app}"].id
          secret = aws_cognito_user_pool_client.monitoring["${env}-${app}"].client_secret
        }
      }
    }
  }
}
