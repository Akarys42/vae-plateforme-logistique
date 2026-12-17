#!/usr/bin/env bash
# Terraform plan of one environment for the infra pipeline.
#
# Writes, in the output directory:
#   plan.txt   the plan as text, account ID and administrator addresses replaced by
#              placeholders (it goes to a pull request comment of a public repository);
#   summary    the "Plan: ..." line, or "No changes.";
# and, under GitHub Actions, the step outputs:
#   exists=true|false   the environment has resources (it is created and running);
#   changes=true|false  the plan changes something.
#
# Needs: AWS credentials (role infra-plan or infra-apply), TF_VAR_admin_cidrs,
# TF_VAR_ssh_public_key and, optionally, TF_VAR_pipeline_ssh_public_key.
#
# Usage: scripts/ci/terraform-plan.sh <preprod|prod> <output dir> [plan|destroy]
set -euo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod> <output dir> [plan|destroy]}"
OUT_DIR="${2:?Usage: $0 <preprod|prod> <output dir> [plan|destroy]}"
MODE="${3:-plan}"
PROJECT=vae-plateforme-logistique
TF_DIR=terraform/platform
TF=(terraform "-chdir=$TF_DIR")

mkdir -p "$OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)
account=$(aws sts get-caller-identity --query Account --output text)
[[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::add-mask::$account"

"${TF[@]}" init -input=false -no-color -reconfigure \
  -backend-config="bucket=$PROJECT-tfstate-$account" >/dev/null
"${TF[@]}" workspace select -or-create "$ENV_NAME" >/dev/null

state=$("${TF[@]}" state list 2>/dev/null || true)
if grep -q '^module\.compute\.' <<< "$state"; then exists=true; else exists=false; fi

plan_args=(-input=false -no-color -lock-timeout=5m -detailed-exitcode
  "-var-file=environments/$ENV_NAME.tfvars" "-out=$OUT_DIR/tfplan")
[[ "$MODE" == destroy ]] && plan_args+=(-destroy)

set +e
"${TF[@]}" plan "${plan_args[@]}" > "$OUT_DIR/plan.raw" 2>&1
rc=$?
set -e
# 0: no changes, 2: changes, 1: error.
if [[ $rc -eq 1 ]]; then
  cat "$OUT_DIR/plan.raw"
  exit 1
fi
changes=$([[ $rc -eq 2 ]] && echo true || echo false)

# Placeholders for the values kept out of the repository and its public pages.
sed_args=(-e "s/$account/<account-id>/g")
for cidr in $(jq -r '.[]' <<< "${TF_VAR_admin_cidrs:-[]}"); do
  sed_args+=(-e "s#${cidr//./\\.}#<admin-cidr>#g" -e "s#${cidr%/*}#<admin-address>#g")
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::add-mask::${cidr%/*}"
done
sed "${sed_args[@]}" "$OUT_DIR/plan.raw" > "$OUT_DIR/plan.txt"
rm -f "$OUT_DIR/plan.raw"

grep -E '^(Plan:|No changes\.)' "$OUT_DIR/plan.txt" | tail -1 > "$OUT_DIR/summary" || true
[[ -s "$OUT_DIR/summary" ]] || echo "Plan computed." > "$OUT_DIR/summary"
cat "$OUT_DIR/plan.txt"

echo "Environment $ENV_NAME: exists=$exists, changes=$changes ($(cat "$OUT_DIR/summary"))"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "exists=$exists" >> "$GITHUB_OUTPUT"
  echo "changes=$changes" >> "$GITHUB_OUTPUT"
fi
