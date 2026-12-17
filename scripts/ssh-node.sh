#!/usr/bin/env bash
# Open an SSH session on a server of an environment: lists the running instances
# (bastion and Kubernetes nodes), lets you pick one, then connects through the bastion
# with the same SSH options as Ansible (per-environment known_hosts file).
#
# Usage: scripts/ssh-node.sh <preprod|prod> [private key] [user]
set -euo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod> [private key] [user]}"
KEY="${2:-$HOME/.ssh/vae-plateforme}"
SSH_USER="${3:-ubuntu}"
PROJECT="vae-plateforme-logistique"
KNOWN_HOSTS="ansible/.ansible/known_hosts-${ENV_NAME}"

[[ -f "$KEY" ]] || { echo "Missing private key: $KEY" >&2; exit 2; }
mkdir -p "$(dirname "$KNOWN_HOSTS")"

# One line per instance: name, role, zone, private IP, public IP (or None).
# shellcheck disable=SC2016  # backquotes are JMESPath literals
mapfile -t instances < <(aws ec2 describe-instances --output text \
  --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Environment,Values=$ENV_NAME" \
            "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value, Tags[?Key==`Role`]|[0].Value, Placement.AvailabilityZone, PrivateIpAddress, PublicIpAddress]' \
  | sed "s/^${PROJECT}-${ENV_NAME}-//" | sort)

if [[ ${#instances[@]} -eq 0 ]]; then
  echo "No running instance in $ENV_NAME: make up ENV=$ENV_NAME" >&2
  exit 1
fi

bastion_ip=""
labels=()
for line in "${instances[@]}"; do
  read -r name role zone private_ip public_ip <<<"$line"
  [[ "$role" == "bastion" ]] && bastion_ip="$public_ip"
  labels+=("$(printf '%-16s %-14s %-11s %s' "$name" "$role" "$zone" "$private_ip")")
done
[[ -n "$bastion_ip" ]] || { echo "No bastion found in $ENV_NAME." >&2; exit 1; }

echo "Servers of $ENV_NAME:"
printf '    %-16s %-14s %-11s %s\n' NAME ROLE ZONE "PRIVATE IP"
PS3="Server number (Ctrl+C to quit): "
select choice in "${labels[@]}"; do
  [[ -n "${choice:-}" ]] && break
  echo "Invalid choice."
done

read -r name role _ private_ip public_ip <<<"${instances[$((REPLY - 1))]}"
ssh_opts=(-i "$KEY" -o "UserKnownHostsFile=$KNOWN_HOSTS" -o StrictHostKeyChecking=accept-new)

echo "Connecting to $name ($private_ip)..."
if [[ "$role" == "bastion" ]]; then
  exec ssh "${ssh_opts[@]}" "$SSH_USER@$public_ip"
fi
exec ssh "${ssh_opts[@]}" \
  -o "ProxyCommand=ssh -W %h:%p -q ${ssh_opts[*]} $SSH_USER@$bastion_ip" \
  "$SSH_USER@$private_ip"
