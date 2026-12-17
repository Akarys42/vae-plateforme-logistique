#!/usr/bin/env bash
# One-time (and idempotent) GitHub setup of the pipelines (phase 6), from the
# workstation, with the GitHub CLI (gh auth login) and the AWS profile of the project.
#
# Creates or updates:
#   - the GitHub environments the pipeline roles trust (terraform/bootstrap/roles.tf):
#       preprod        config and app pipelines, no approval;
#       prod           config and app pipelines, approval by the repository owner;
#       preprod-infra  infra pipeline (apply, destroy), approval;
#       prod-infra     infra pipeline (apply, destroy), approval;
#     all limited to the main branch (and v* tags for preprod and prod);
#   - the secrets: AWS account ID and administrator address (repository), pipeline SSH
#     private key and Ansible Vault password (environments preprod and prod only);
#   - the variables: administrator and pipeline SSH public keys (not secret).
# The pipeline key pair (~/.ssh/vae-pipeline) is generated if it does not exist.
# Rerun it when the public address of the workstation changes (ADMIN_CIDRS).
#
# Usage: scripts/setup-github.sh [aws profile] [vault password file] [admin public key]
set -euo pipefail

PROFILE="${1:-vae-admin}"
VAULT_PASSWORD_FILE="${2:-$HOME/.config/vae-plateforme/vault-password}"
ADMIN_PUBLIC_KEY="${3:-$HOME/.ssh/vae-plateforme.pub}"
PIPELINE_KEY="${PIPELINE_KEY:-$HOME/.ssh/vae-pipeline}"
REPOSITORY="${REPOSITORY:-Akarys42/vae-plateforme-logistique}"

command -v gh >/dev/null || { echo "GitHub CLI not found: https://cli.github.com/ then gh auth login" >&2; exit 2; }
gh auth status >/dev/null 2>&1 || { echo "Not signed in to GitHub: gh auth login" >&2; exit 2; }
[[ -f "$ADMIN_PUBLIC_KEY" ]] || { echo "Missing $ADMIN_PUBLIC_KEY" >&2; exit 2; }
[[ -f "$VAULT_PASSWORD_FILE" ]] || { echo "Missing vault password file $VAULT_PASSWORD_FILE" >&2; exit 2; }
account=$(aws sts get-caller-identity --profile "$PROFILE" --query Account --output text) || {
  echo "No valid AWS session: make login" >&2; exit 2; }

if [[ ! -f "$PIPELINE_KEY" ]]; then
  ssh-keygen -t ed25519 -N "" -C vae-pipeline -f "$PIPELINE_KEY"
  echo "Pipeline key pair created: $PIPELINE_KEY(.pub)"
fi

api() { gh api --header "X-GitHub-Api-Version: 2022-11-28" "$@"; }
owner_id=$(api user --jq .id)

# environment <name> <reviewers: yes|no> <branch and tag patterns...>
environment() {
  local name="$1" reviewers="$2"; shift 2
  local protection
  if [[ "$reviewers" == yes ]]; then
    protection=$(printf '"reviewers": [{"type": "User", "id": %s}], "prevent_self_review": false,' "$owner_id")
  else
    protection='"reviewers": [],'
  fi
  api --method PUT "repos/$REPOSITORY/environments/$name" --input - >/dev/null <<JSON
{ $protection "wait_timer": 0,
  "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true } }
JSON
  local existing pattern type
  existing=$(api "repos/$REPOSITORY/environments/$name/deployment-branch-policies" \
    --jq '.branch_policies[] | "\(.type // "branch"):\(.name)"')
  for pattern in "$@"; do
    type="${pattern%%:*}"
    grep -qxF "$pattern" <<< "$existing" && continue
    api --method POST "repos/$REPOSITORY/environments/$name/deployment-branch-policies" \
      -f "name=${pattern#*:}" -f "type=$type" >/dev/null
  done
  echo "Environment $name: approval=$reviewers, refs: $*"
}

environment preprod no branch:main tag:v*
environment prod yes branch:main tag:v*
environment preprod-infra yes branch:main
environment prod-infra yes branch:main

admin_address=$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')
gh secret set AWS_ACCOUNT_ID --repo "$REPOSITORY" --body "$account"
gh secret set ADMIN_CIDRS --repo "$REPOSITORY" --body "[\"$admin_address/32\"]"
gh variable set SSH_PUBLIC_KEY --repo "$REPOSITORY" --body "$(cat "$ADMIN_PUBLIC_KEY")"
gh variable set PIPELINE_SSH_PUBLIC_KEY --repo "$REPOSITORY" --body "$(cat "$PIPELINE_KEY.pub")"
for env in preprod prod; do
  gh secret set PIPELINE_SSH_PRIVATE_KEY --repo "$REPOSITORY" --env "$env" < "$PIPELINE_KEY"
  gh secret set ANSIBLE_VAULT_PASSWORD --repo "$REPOSITORY" --env "$env" < "$VAULT_PASSWORD_FILE"
done

echo
echo "Done. Administrator address allowed by the pipelines: $admin_address/32"
echo "Environments created after this key: the pipeline key is installed by cloud-init."
echo "Environment already running: run make config ENV=<env> once to install it."
