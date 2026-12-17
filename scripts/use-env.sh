# Point kubectl and helm at the cluster of one environment, in the current shell.
# Must be sourced (an executed script cannot change the caller's environment):
#
#   source scripts/use-env.sh <preprod|prod>
#
# Exports KUBECONFIG to ansible/.kube/kubeconfig-<env> (written by "make config ENV=...")
# and VAE_ENV, then shows the active context. The API is reached through the SSH tunnel:
# "make tunnel ENV=<env>" in another terminal. Both environments use the local port 6443,
# so only one tunnel can be open at a time. Works in bash and zsh.

# shellcheck shell=bash
if [ -n "${ZSH_VERSION:-}" ]; then
  # shellcheck disable=SC2296  # zsh-only expansion: path of the sourced file
  _vae_script="${(%):-%x}"
else
  _vae_script="${BASH_SOURCE[0]:-$0}"
fi

if [ "$_vae_script" = "$0" ] && [ -z "${ZSH_VERSION:-}" ]; then
  echo "This script must be sourced: source scripts/use-env.sh <preprod|prod>" >&2
  unset _vae_script
  exit 2
fi

_vae_use_env() {
  local env_name="${1:-}" repo_root kubeconfig
  case "$env_name" in
    preprod|prod) ;;
    *) echo "Usage: source scripts/use-env.sh <preprod|prod>" >&2; return 2 ;;
  esac

  repo_root="$(cd "$(dirname "$_vae_script")/.." && pwd)" || return 1
  kubeconfig="$repo_root/ansible/.kube/kubeconfig-$env_name"
  if [ ! -f "$kubeconfig" ]; then
    echo "Missing $kubeconfig: run \"make config ENV=$env_name\" first." >&2
    return 1
  fi

  export KUBECONFIG="$kubeconfig"
  export VAE_ENV="$env_name"
  echo "KUBECONFIG=$KUBECONFIG"
  if command -v kubectl >/dev/null 2>&1; then
    echo "Context: $(kubectl config current-context 2>/dev/null)"
  fi
  echo "Tunnel needed in another terminal: make tunnel ENV=$env_name"
}

_vae_use_env "$@"
_vae_rc=$?
unset -f _vae_use_env
unset _vae_script
# shellcheck disable=SC2317  # reached when sourced
return "$_vae_rc" 2>/dev/null || exit "$_vae_rc"
