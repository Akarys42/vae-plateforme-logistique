#!/usr/bin/env bash
# Delete the EBS volumes created by the EBS CSI driver (phase 3) for an environment, and
# their snapshots. Terraform does not know them, so "make down" calls this script once
# the instances are terminated and the volumes detached.
# Only volumes tagged by the driver (ebs.csi.aws.com/cluster=true) with the project and
# environment tags are touched.
#
# Usage: scripts/delete-volumes.sh <preprod|prod> [profile] [region]
set -euo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod> [profile] [region]}"
PROFILE="${2-${AWS_PROFILE:-vae-admin}}"
# An empty profile ("") uses the credentials of the environment (pipelines, OIDC).
REGION="${3:-${AWS_REGION:-eu-west-3}}"
PROJECT=vae-plateforme-logistique
aws_() { aws ${PROFILE:+--profile "$PROFILE"} --region "$REGION" --output text "$@"; }

# shellcheck disable=SC2054  # commas belong to the AWS CLI filter syntax
filters=(
  Name=tag:ebs.csi.aws.com/cluster,Values=true
  "Name=tag:Project,Values=$PROJECT"
  "Name=tag:Environment,Values=$ENV_NAME"
)

# Volumes still attached when the instances are being terminated: wait until they are
# detached ("available"), five minutes at most.
for _ in $(seq 30); do
  busy=$(aws_ ec2 describe-volumes --filters "${filters[@]}" Name=status,Values=in-use,creating \
    --query 'Volumes[].VolumeId')
  [[ -z "${busy//[[:space:]]/}" ]] && break
  echo "Waiting for volumes to detach: $busy"
  sleep 10
done

volumes=$(aws_ ec2 describe-volumes --filters "${filters[@]}" Name=status,Values=available \
  --query 'Volumes[].VolumeId')
for volume in $volumes; do
  echo "Deleting volume $volume"
  aws_ ec2 delete-volume --volume-id "$volume"
done

# Daily snapshots of those volumes (Data Lifecycle Manager copies the volume tags).
snapshots=$(aws_ ec2 describe-snapshots --owner-ids self --filters "${filters[@]}" \
  --query 'Snapshots[].SnapshotId')
for snapshot in $snapshots; do
  echo "Deleting snapshot $snapshot"
  aws_ ec2 delete-snapshot --snapshot-id "$snapshot"
done

echo "EBS CSI volumes of $ENV_NAME: $(wc -w <<<"$volumes") deleted, snapshots: $(wc -w <<<"$snapshots") deleted."
