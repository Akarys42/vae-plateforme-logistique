#!/usr/bin/env bash
# Kubernetes access of the app and platform pipelines (phase 6), without any stored
# cluster credential:
#   1. an SSH tunnel through the bastion to the private API (internal load balancer),
#      on 127.0.0.1:6443, as "make tunnel" does on the workstation;
#   2. a token of the pipeline's service account, valid one hour, requested on the first
#      control plane node with the administrator kubeconfig of the automation account:
#        app/app-deployer                Role limited to the app namespace (SEC4), app pipeline
#        kube-system/platform-deployer   cluster administrator, platform pipeline (Helm)
#   3. a kubeconfig that uses them, written to the given path.
# The runner address must already be allowed on the bastion (runner-access.sh open).
#
# Usage: scripts/ci/cluster-access.sh <preprod|prod> <ssh private key> <kubeconfig path>
#          [namespace/service account, default app/app-deployer]
set -euo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod> <ssh private key> <kubeconfig path>}"
SSH_KEY="${2:?Usage: $0 <preprod|prod> <ssh private key> <kubeconfig path>}"
KUBECONFIG_OUT="${3:?Usage: $0 <preprod|prod> <ssh private key> <kubeconfig path>}"
PROJECT=vae-plateforme-logistique
DOMAIN=vae-ambre-bertucci.eu
ACCOUNT="${4:-app/app-deployer}"
NAMESPACE="${ACCOUNT%%/*}"
SERVICE_ACCOUNT="${ACCOUNT#*/}"
TOKEN_DURATION=1h
LOCAL_PORT="${LOCAL_PORT:-6443}"
REGION="${AWS_REGION:-eu-west-3}"
API_HOST="api.$ENV_NAME.$DOMAIN"

instance_ip() { # <role> <PublicIpAddress|PrivateIpAddress>
  aws --region "$REGION" --output text ec2 describe-instances \
    --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Environment,Values=$ENV_NAME" \
              "Name=tag:Role,Values=$1" Name=instance-state-name,Values=running \
    --query "sort_by(Reservations[].Instances[], &(Tags[?Key=='Name']|[0].Value))[0].$2"
}

bastion=$(instance_ip bastion PublicIpAddress)
control_plane=$(instance_ip control-plane PrivateIpAddress)
for value in "$bastion" "$control_plane"; do
  [[ "$value" =~ ^[0-9.]+$ ]] || { echo "Environment $ENV_NAME not found (bastion or control plane missing)." >&2; exit 3; }
done
[[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::add-mask::$bastion"

# Host keys change at each creation of the environment: they are accepted the first
# time within this job only (fresh known_hosts file on a disposable runner).
known_hosts=$(mktemp)
ssh_options=(-i "$SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes
  -o UserKnownHostsFile="$known_hosts" -o StrictHostKeyChecking=accept-new
  -o ConnectTimeout=10 -o ConnectionAttempts=6 -o ServerAliveInterval=30)

# ProxyCommand rather than ProxyJump, which ignores these options for the bastion hop.
node_ssh() {
  ssh "${ssh_options[@]}" \
    -o ProxyCommand="ssh ${ssh_options[*]} -W %h:%p -q ubuntu@$bastion" \
    "ubuntu@$control_plane" "$@"
}

echo "Opening the tunnel to $API_HOST:6443 through the bastion"
ssh "${ssh_options[@]}" -f -N -o ExitOnForwardFailure=yes \
  -L "127.0.0.1:$LOCAL_PORT:$API_HOST:6443" "ubuntu@$bastion"

echo "Requesting a $TOKEN_DURATION token for $NAMESPACE/$SERVICE_ACCOUNT"
token=$(node_ssh kubectl --namespace "$NAMESPACE" create token "$SERVICE_ACCOUNT" --duration "$TOKEN_DURATION")
[[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::add-mask::$token"
# Quoted for the remote shell as well.
ca_data=$(node_ssh "kubectl config view --raw --output 'jsonpath={.clusters[0].cluster.certificate-authority-data}'")
[[ -n "$token" && -n "$ca_data" ]] || { echo "Could not read the token or the cluster CA." >&2; exit 4; }

umask 077
mkdir -p "$(dirname "$KUBECONFIG_OUT")"
cat > "$KUBECONFIG_OUT" <<KUBECONFIG
apiVersion: v1
kind: Config
clusters:
  - name: vae-$ENV_NAME
    cluster:
      server: https://127.0.0.1:$LOCAL_PORT
      # The API certificate holds the load balancer name, not 127.0.0.1.
      tls-server-name: $API_HOST
      certificate-authority-data: $ca_data
users:
  - name: $SERVICE_ACCOUNT
    user:
      token: $token
contexts:
  - name: $SERVICE_ACCOUNT@vae-$ENV_NAME
    context:
      cluster: vae-$ENV_NAME
      user: $SERVICE_ACCOUNT
      namespace: $NAMESPACE
current-context: $SERVICE_ACCOUNT@vae-$ENV_NAME
KUBECONFIG

KUBECONFIG="$KUBECONFIG_OUT" kubectl auth can-i create deployments --namespace "$NAMESPACE" >/dev/null
echo "Kubernetes API reachable as $NAMESPACE/$SERVICE_ACCOUNT."
