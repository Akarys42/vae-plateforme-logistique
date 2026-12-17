#!/usr/bin/env bash
# Install helmfile and the helm-diff plugin it uses (helm/platform), checked against their
# SHA-256: on the workstation (make helm-deps, WSL) and in the platform pipeline. Helm 4
# itself is a prerequisite (phase 4). Linux amd64.
# Usage: scripts/install-helmfile.sh [binary directory, default ~/.local/bin]
set -euo pipefail

BIN_DIR="${1:-$HOME/.local/bin}"
HELMFILE_VERSION=1.9.0
HELMFILE_SHA256=8508bb7791ec5e934810f41f5d4919677819723499153245d182294c103ba563
HELM_DIFF_VERSION=3.15.16
HELM_DIFF_SHA256=41396f43a9cbd78831d72cd28f30e828a2d8f158d0c9c1acacfe1bafbaeb703f

command -v helm >/dev/null || { echo "Helm 4 not found: https://helm.sh/docs/intro/install/" >&2; exit 2; }
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# download <url> <sha256> <file>
download() {
  curl -fsSL --retry 3 -o "$work_dir/$3" "$1"
  echo "$2  $work_dir/$3" | sha256sum --check --quiet
}

download "https://github.com/helmfile/helmfile/releases/download/v${HELMFILE_VERSION}/helmfile_${HELMFILE_VERSION}_linux_amd64.tar.gz" \
  "$HELMFILE_SHA256" helmfile.tar.gz
mkdir -p "$BIN_DIR"
tar -xzf "$work_dir/helmfile.tar.gz" -C "$BIN_DIR" helmfile
echo "helmfile $HELMFILE_VERSION installed in $BIN_DIR"

# Unpacked in the plugin directory of Helm: "helm plugin install" of Helm 4 asks for a
# signature that helm-diff does not publish, the SHA-256 above plays that role.
download "https://github.com/databus23/helm-diff/releases/download/v${HELM_DIFF_VERSION}/helm-diff-linux-amd64.tgz" \
  "$HELM_DIFF_SHA256" helm-diff.tgz
plugins_dir="$(helm env HELM_PLUGINS)"
mkdir -p "$plugins_dir"
rm -rf "$plugins_dir/diff"
tar -xzf "$work_dir/helm-diff.tgz" -C "$plugins_dir"
echo "helm-diff $(helm diff version) installed in $plugins_dir"
