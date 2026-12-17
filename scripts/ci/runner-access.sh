#!/usr/bin/env bash
# Temporary SSH access of a GitHub Actions runner to the bastion (flow F5, SEC2).
#
# GitHub publishes thousands of address ranges for its hosted runners, far more than
# the 60 rules of a security group. Each job that needs the bastion therefore adds the
# public address of its own runner (/32) at the start, and removes it at the end, even
# after a failure (step "if: always()"). Rules left by a cancelled job are removed at
# the next "open": the jobs of an environment never overlap (concurrency group).
#
# Usage: scripts/ci/runner-access.sh <open|close> <preprod|prod>
# Needs AWS credentials (role config or app) with the runner-access policy.
set -euo pipefail

ACTION="${1:?Usage: $0 <open|close> <preprod|prod>}"
ENV_NAME="${2:?Usage: $0 <open|close> <preprod|prod>}"
PROJECT=vae-plateforme-logistique
DESCRIPTION_PREFIX="F5 GitHub Actions runner"
REGION="${AWS_REGION:-eu-west-3}"
aws_() { aws --region "$REGION" --output text "$@"; }

group_id=$(aws_ ec2 describe-security-groups \
  --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Environment,Values=$ENV_NAME" \
            "Name=tag:Name,Values=$PROJECT-$ENV_NAME-bastion" \
  --query 'SecurityGroups[0].GroupId')
if [[ -z "$group_id" || "$group_id" == "None" ]]; then
  echo "No bastion security group for $ENV_NAME: is the environment created?" >&2
  exit 3
fi

# Rules added by earlier runs (description prefix), whatever their address.
stale_rules=$(aws_ ec2 describe-security-group-rules \
  --filters "Name=group-id,Values=$group_id" \
  --query "SecurityGroupRules[?!IsEgress && starts_with(Description || '', '$DESCRIPTION_PREFIX')].SecurityGroupRuleId")

revoke_runner_rules() {
  [[ -z "${stale_rules//[[:space:]]/}" || "$stale_rules" == "None" ]] && return 0
  # shellcheck disable=SC2086  # one argument per rule ID
  aws_ ec2 revoke-security-group-ingress --group-id "$group_id" \
    --security-group-rule-ids $stale_rules >/dev/null
  echo "Removed runner rule(s): $stale_rules"
}

case "$ACTION" in
  open)
    revoke_runner_rules
    address=$(curl -fsS --retry 3 https://checkip.amazonaws.com | tr -d '[:space:]')
    [[ "$address" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo "Unexpected runner address: $address" >&2; exit 2; }
    # The address appears in public logs otherwise (public repository).
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::add-mask::$address"
    run="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
    aws_ ec2 authorize-security-group-ingress --group-id "$group_id" \
      --ip-permissions "IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=$address/32,Description=\"$DESCRIPTION_PREFIX $run\"}]" \
      >/dev/null
    echo "SSH from the runner allowed on the $ENV_NAME bastion (run $run)."
    ;;
  close)
    revoke_runner_rules
    ;;
  *)
    echo "Unknown action $ACTION (open or close)" >&2
    exit 2
    ;;
esac
