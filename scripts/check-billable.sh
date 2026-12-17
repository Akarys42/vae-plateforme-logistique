#!/usr/bin/env bash
# List AWS billable resources still present in the project region.
# Run at the end of a session, after "make down": the output must be empty.
# Exit code: 0 if nothing remains, 1 otherwise, 2 on error.
#
# Usage: scripts/check-billable.sh [profile] [region]
set -euo pipefail

PROFILE="${1-${AWS_PROFILE:-vae-admin}}"
# An empty profile ("") uses the credentials of the environment (pipelines, OIDC).
REGION="${2:-${AWS_REGION:-eu-west-3}}"
aws_() { aws ${PROFILE:+--profile "$PROFILE"} --region "$REGION" --output text "$@"; }

aws_ sts get-caller-identity --query Account >/dev/null || {
  echo "No valid AWS session: run \"aws sso login --profile $PROFILE\"." >&2
  exit 2
}

found=0
report() {
  local label="$1" lines="$2"
  [[ -z "${lines//[[:space:]]/}" || "$lines" == "None" ]] && return 0
  found=1
  echo "== $label"
  printf "   %s\n" "${lines//$'\n'/$'\n   '}"
}

# shellcheck disable=SC2016  # backquotes are JMESPath literals, not shell expansion
report "EC2 instances (not terminated)" "$(aws_ ec2 describe-instances \
  --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].[InstanceId,InstanceType,State.Name,Tags[?Key==`Name`]|[0].Value]')"

report "EBS volumes" "$(aws_ ec2 describe-volumes \
  --query 'Volumes[].[VolumeId,Size,State]')"

report "EBS snapshots owned by the account" "$(aws_ ec2 describe-snapshots --owner-ids self \
  --query 'Snapshots[].[SnapshotId,VolumeSize,StartTime]')"

report "NAT gateways" "$(aws_ ec2 describe-nat-gateways \
  --filter Name=state,Values=pending,available \
  --query 'NatGateways[].[NatGatewayId,SubnetId,State]')"

report "Elastic IP addresses" "$(aws_ ec2 describe-addresses \
  --query 'Addresses[].[PublicIp,AllocationId,AssociationId]')"

report "Load balancers (ALB, NLB)" "$(aws_ elbv2 describe-load-balancers \
  --query 'LoadBalancers[].[LoadBalancerName,Type,State.Code]')"

report "Classic load balancers" "$(aws_ elb describe-load-balancers \
  --query 'LoadBalancerDescriptions[].[LoadBalancerName]')"

report "Interface VPC endpoints" "$(aws_ ec2 describe-vpc-endpoints \
  --filters Name=vpc-endpoint-type,Values=Interface \
  --query 'VpcEndpoints[].[VpcEndpointId,ServiceName]')"

# Print the IDs, among the comma-separated list given, of EC2 resources of one
# type that still exist (and are not terminated or being deleted).
# Return 3 when the type is not handled here.
live_ec2_ids() {
  local type="$1" ids="$2"
  case "$type" in
    instance) aws_ ec2 describe-instances --filters "Name=instance-id,Values=$ids" \
        Name=instance-state-name,Values=pending,running,stopping,stopped \
        --query 'Reservations[].Instances[].InstanceId' ;;
    volume) aws_ ec2 describe-volumes --filters "Name=volume-id,Values=$ids" \
        Name=status,Values=creating,available,in-use --query 'Volumes[].VolumeId' ;;
    natgateway) aws_ ec2 describe-nat-gateways --filter "Name=nat-gateway-id,Values=$ids" \
        Name=state,Values=pending,available --query 'NatGateways[].NatGatewayId' ;;
    vpc-endpoint) aws_ ec2 describe-vpc-endpoints --filters "Name=vpc-endpoint-id,Values=$ids" \
        Name=vpc-endpoint-state,Values=pendingAcceptance,pending,available \
        --query 'VpcEndpoints[].VpcEndpointId' ;;
    elastic-ip) aws_ ec2 describe-addresses --filters "Name=allocation-id,Values=$ids" \
        --query 'Addresses[].AllocationId' ;;
    security-group) aws_ ec2 describe-security-groups --filters "Name=group-id,Values=$ids" \
        --query 'SecurityGroups[].GroupId' ;;
    security-group-rule) aws_ ec2 describe-security-group-rules \
        --filters "Name=security-group-rule-id,Values=$ids" \
        --query 'SecurityGroupRules[].SecurityGroupRuleId' ;;
    subnet) aws_ ec2 describe-subnets --filters "Name=subnet-id,Values=$ids" \
        --query 'Subnets[].SubnetId' ;;
    vpc) aws_ ec2 describe-vpcs --filters "Name=vpc-id,Values=$ids" --query 'Vpcs[].VpcId' ;;
    route-table) aws_ ec2 describe-route-tables --filters "Name=route-table-id,Values=$ids" \
        --query 'RouteTables[].RouteTableId' ;;
    internet-gateway) aws_ ec2 describe-internet-gateways \
        --filters "Name=internet-gateway-id,Values=$ids" \
        --query 'InternetGateways[].InternetGatewayId' ;;
    network-interface) aws_ ec2 describe-network-interfaces \
        --filters "Name=network-interface-id,Values=$ids" \
        --query 'NetworkInterfaces[].NetworkInterfaceId' ;;
    *) return 3 ;;
  esac
}

# The Resource Groups Tagging API is eventually consistent: deleted resources
# stay in its index for a while after "make down" (terminated instances,
# deleted NAT gateways, subnets...). Each ARN it returns is checked against the
# owning service API; ARNs of types not handled are reported as unverified.
tagged_ephemeral_live() {
  local arns arn service rest type live rc
  local -A ids_by_type=() arn_prefix=()
  arns=$(aws_ resourcegroupstaggingapi get-resources \
    --tag-filters Key=Lifecycle,Values=ephemeral \
    --query 'ResourceTagMappingList[].[ResourceARN]')
  while read -r arn; do
    arn=${arn%$'\r'}
    [[ -z "$arn" || "$arn" == "None" ]] && continue
    IFS=: read -r _ _ service _ _ rest <<<"$arn"
    if [[ "$service" == ec2 && "$rest" == */* ]]; then
      type=${rest%%/*}
      ids_by_type[$type]+="${ids_by_type[$type]:+,}${rest#*/}"
      arn_prefix[$type]=${arn%/*}
    else
      echo "$arn (not verified)"
    fi
  done <<<"$arns"
  for type in "${!ids_by_type[@]}"; do
    rc=0
    live=$(live_ec2_ids "$type" "${ids_by_type[$type]}") || rc=$?
    case $rc in
      0) for id in ${live//$'\r'/}; do echo "${arn_prefix[$type]}/$id"; done ;;
      3) tr ',' '\n' <<<"${ids_by_type[$type]}" | sed "s|^|${arn_prefix[$type]}/|; s|$| (not verified)|" ;;
      *) echo "Cannot check EC2 resources of type $type." >&2; exit 2 ;;
    esac
  done
}

tagged=$(tagged_ephemeral_live) || exit 2
report "Resources tagged Lifecycle=ephemeral" "$tagged"

if [[ $found -eq 0 ]]; then
  echo "No ephemeral billable resource left in $REGION."
else
  echo
  echo "Billable resources remain in $REGION: run \"make down\" or delete them." >&2
fi
exit $found
