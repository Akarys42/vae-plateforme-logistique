#!/usr/bin/env bash
# On-demand EBS snapshot of the database volumes of an environment (BF6), the
# same volumes as the daily Data Lifecycle Manager policy (tag Snapshot=daily). The
# environment rarely lives until the 02:00 UTC run: this gives the proof in session.
# The snapshots are crash-consistent (taken while PostgreSQL runs): a second line of
# defence behind the WAL archive and the base backups in S3, which stay the main restore
# path. They carry the tags that "make down" (scripts/delete-volumes.sh) and
# scripts/check-billable.sh look for.
#
# Usage: scripts/db-snapshot.sh <preprod|prod> [profile] [region]
set -euo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod> [profile] [region]}"
PROFILE="${2:-${AWS_PROFILE:-vae-admin}}"
REGION="${3:-${AWS_REGION:-eu-west-3}}"
PROJECT=vae-plateforme-logistique
aws_() { aws --profile "$PROFILE" --region "$REGION" --output text "$@"; }

volumes=$(aws_ ec2 describe-volumes --filters "Name=tag:Snapshot,Values=daily" \
  "Name=tag:Project,Values=$PROJECT" "Name=tag:Environment,Values=$ENV_NAME" Name=status,Values=in-use \
  --query "Volumes[].[VolumeId,Tags[?Key=='kubernetes.io/created-for/pvc/name']|[0].Value]")
[[ -n "${volumes//[[:space:]]/}" ]] || { echo "No volume tagged Snapshot=daily in $ENV_NAME."; exit 1; }

snapshots=()
while read -r volume pvc; do
  [[ -n "$volume" ]] || continue
  tags="{Key=Name,Value=$PROJECT-$ENV_NAME-$pvc},{Key=Project,Value=$PROJECT},{Key=Environment,Value=$ENV_NAME}"
  tags+=",{Key=Lifecycle,Value=ephemeral},{Key=ebs.csi.aws.com/cluster,Value=true},{Key=Snapshot,Value=manual}"
  snapshot=$(aws_ ec2 create-snapshot --volume-id "$volume" \
    --description "make db-snapshot $ENV_NAME $pvc $(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --tag-specifications "ResourceType=snapshot,Tags=[$tags]" \
    --query SnapshotId)
  echo "Snapshot $snapshot of $volume ($pvc) started"
  snapshots+=("$snapshot")
done <<<"$volumes"

echo "Waiting for the snapshots to complete (a few minutes for small volumes)..."
aws_ ec2 wait snapshot-completed --snapshot-ids "${snapshots[@]}"
aws_ ec2 describe-snapshots --snapshot-ids "${snapshots[@]}" \
  --query 'Snapshots[].[SnapshotId,VolumeId,VolumeSize,StartTime,State,Encrypted]'
