#!/usr/bin/env bash
# Phase 5 proofs, after "make app-deploy" (tunnel open, KUBECONFIG and AWS profile set by
# the Makefile):
#   - three instances in three zones, synchronous replication, replication lag;
#   - continuous WAL archiving and base backups in the S3 bucket of the environment;
#   - daily EBS snapshot policy and the snapshots of the database volumes.
# Usage: scripts/db-check.sh <preprod|prod>
set -uo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod>}"
KUBECTL="${KUBECTL:-kubectl}"
NAMESPACE=app
CLUSTER=logistics-db
OBJECT_STORE=logistics-db-backups
PROJECT=vae-plateforme-logistique
k() { "$KUBECTL" --namespace "$NAMESPACE" "$@"; }
failures=0
check() { # check <description> <command...>
  local description=$1; shift
  if "$@" >/dev/null 2>&1; then echo "OK    $description"; else echo "FAIL  $description"; failures=$((failures + 1)); fi
}
section() { printf '\n== %s\n' "$1"; }

primary=$(k get cluster "$CLUSTER" -o jsonpath='{.status.currentPrimary}' 2>/dev/null)
[[ -n "$primary" ]] || { echo "Cluster $CLUSTER not found: make app-deploy ENV=$ENV_NAME (with make tunnel open)"; exit 2; }
# SQL on an instance, through the local socket of the postgres container (no network
# access to the database is needed, nor any password).
sql() { # sql <pod> <query>
  k exec "$1" --container postgres -- psql --dbname logistics --no-psqlrc --tuples-only --no-align \
    --field-separator ' | ' --command "$2"
}
date -Iseconds

section "Cluster and instances (BF5, HA7)"
k get cluster "$CLUSTER"
zone_of_node() { "$KUBECTL" get node "$1" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}'; }
printf '%-18s %-10s %-24s %-12s %s\n' INSTANCE ROLE NODE ZONE VOLUME
while read -r pod role node; do
  pvc_volume=$(k get pvc "$pod" -o jsonpath='{.spec.volumeName}' 2>/dev/null)
  printf '%-18s %-10s %-24s %-12s %s\n' "$pod" "$role" "$node" "$(zone_of_node "$node")" "$pvc_volume"
done < <(k get pods -l "cnpg.io/cluster=$CLUSTER,cnpg.io/podRole=instance" -o \
  jsonpath='{range .items[*]}{.metadata.name}{" "}{.metadata.labels.cnpg\.io/instanceRole}{" "}{.spec.nodeName}{"\n"}{end}')
check "cluster ready" test "$(k get cluster "$CLUSTER" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" = True
check "3 instances ready" test "$(k get cluster "$CLUSTER" -o jsonpath='{.status.readyInstances}')" = 3

section "Synchronous replication and lag, seen from the primary $primary"
echo "synchronous_standby_names = $(sql "$primary" 'SHOW synchronous_standby_names')"
echo "application_name | state | sync_state | replay_lag | lag_bytes"
replication=$(sql "$primary" "SELECT application_name, state, sync_state, coalesce(replay_lag::text, '0'),
  pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn) FROM pg_stat_replication ORDER BY application_name")
echo "$replication"
check "2 replicas streaming" test "$(grep -c '| streaming |' <<<"$replication")" -eq 2
check "synchronous commit on any 1 replica (quorum)" grep -qi '^ANY 1 ' <<<"$(sql "$primary" 'SHOW synchronous_standby_names')"
check "replicas taking part in the synchronous quorum" grep -Eq '\| (quorum|sync) \|' <<<"$replication"
max_lag=$(awk -F' [|] ' '{ if ($5 > max) max = $5 } END { print max + 0 }' <<<"$replication")
check "replication lag under 16 MiB (one WAL segment): $max_lag bytes" test "$max_lag" -lt 16777216

section "Continuous archiving and base backups (HA8, SLO4)"
k get "objectstores.barmancloud.cnpg.io" "$OBJECT_STORE" -o \
  jsonpath='{"destination: "}{.spec.configuration.destinationPath}{"  retention: "}{.spec.retentionPolicy}{"\n"}'
check "Barman Cloud plugin ready (cnpg-system)" test "$("$KUBECTL" --namespace cnpg-system get deployment \
  -l app.kubernetes.io/name=plugin-barman-cloud -o jsonpath='{.items[0].status.readyReplicas}')" -ge 1
check "continuous archiving working (condition ContinuousArchiving)" \
  test "$(k get cluster "$CLUSTER" -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")].status}')" = True
# PostgreSQL switches to a new WAL segment on archive_timeout only if something was
# written since the last switch: a quiet database archives nothing, and the age of the
# last archive grows while nothing is at risk. What SLO4 bounds is the WAL written but
# not archived yet: the bytes between the end of the last archived segment and the
# current position (empty when the last archived file is a .history or .partial one,
# after a failover: the age alone is then checked).
echo "archived | last archived WAL | at | failed | seconds since last archive | bytes not archived"
archiver=$(sql "$primary" "SELECT archived_count, last_archived_wal, last_archived_time, failed_count,
  round(extract(epoch FROM now() - last_archived_time)),
  CASE WHEN last_archived_wal ~ '^[0-9A-F]{24}\$' THEN greatest(0, pg_wal_lsn_diff(pg_current_wal_lsn(), '0/0')
    - ((('x' || lpad(substr(last_archived_wal, 9, 8), 16, '0'))::bit(64)::bigint * 4294967296)
    + ((('x' || lpad(substr(last_archived_wal, 17, 8), 16, '0'))::bit(64)::bigint + 1)
      * pg_size_bytes(current_setting('wal_segment_size'))))) END
  FROM pg_stat_archiver")
echo "$archiver"
since=$(awk -F' [|] ' '{ print $5 + 0 }' <<<"$archiver")
pending=$(awk -F' [|] ' '{ print $6 }' <<<"$archiver")
if [[ "$pending" == 0 ]]; then
  check "no WAL waiting for the archive (quiet since the last archive, $since s ago, SLO4)" true
else
  check "last WAL archived less than 5 minutes ago ($since s, ${pending:-?} bytes not archived, SLO4)" test "$since" -lt 300
fi
k get scheduledbackups,backups -l "app.kubernetes.io/part-of=logistics" 2>/dev/null || k get scheduledbackups,backups
check "at least one completed base backup" grep -q completed <<<"$(k get backups -o jsonpath='{range .items[*]}{.status.phase}{"\n"}{end}')"
destination=$(k get "objectstores.barmancloud.cnpg.io" "$OBJECT_STORE" -o jsonpath='{.spec.configuration.destinationPath}')
# Archive folder: the cluster name, or another one after a disaster recovery.
server=$(k get cluster "$CLUSTER" -o jsonpath='{.spec.plugins[?(@.isWALArchiver==true)].parameters.serverName}')
server=${server:-$CLUSTER}
if command -v aws >/dev/null && [[ -n "$destination" ]]; then
  listing=$(aws s3 ls "$destination/$server/" --recursive --summarize 2>/dev/null)
  echo "Bucket content under $destination/$server/:"
  echo "  base backup files: $(grep -c '/base/' <<<"$listing")"
  echo "  WAL files:         $(grep -c '/wals/' <<<"$listing")"
  grep -E 'Total (Objects|Size)' <<<"$listing" | sed 's/^/  /'
  check "WAL files and base backup in S3" test "$(grep -c '/wals/' <<<"$listing")" -gt 0 -a "$(grep -c '/base/' <<<"$listing")" -gt 0
fi

section "EBS snapshots of the database volumes (BF6)"
if command -v aws >/dev/null; then
  aws dlm get-lifecycle-policies --query \
    "Policies[?contains(Description, '$PROJECT-$ENV_NAME')].[PolicyId,State,Description]" --output text
  check "daily snapshot policy enabled" grep -q ENABLED <<<"$(aws dlm get-lifecycle-policies --query \
    "Policies[?contains(Description, '$PROJECT-$ENV_NAME')].State" --output text)"
  filters=("Name=tag:Snapshot,Values=daily" "Name=tag:Environment,Values=$ENV_NAME" "Name=tag:Project,Values=$PROJECT")
  echo "Volumes covered by the policy (tag Snapshot=daily):"
  aws ec2 describe-volumes --filters "${filters[@]}" --output text --query \
    "Volumes[].[VolumeId,AvailabilityZone,Size,Encrypted,Tags[?Key=='kubernetes.io/created-for/pvc/name']|[0].Value]" | sed 's/^/  /'
  check "database volumes encrypted and tagged for the snapshots" test "$(aws ec2 describe-volumes \
    --filters "${filters[@]}" Name=encrypted,Values=true --query 'length(Volumes)' --output text)" -ge 3
  echo "Snapshots (daily at 02:00 UTC, or make db-snapshot):"
  aws ec2 describe-snapshots --owner-ids self --filters "Name=tag:Environment,Values=$ENV_NAME" \
    "Name=tag:Project,Values=$PROJECT" --output text --query \
    "Snapshots[].[SnapshotId,VolumeId,StartTime,State,Tags[?Key=='Snapshot']|[0].Value]" | sed 's/^/  /'
else
  echo "AWS CLI not found: S3 and EBS checks skipped."
fi

printf '\n'
if [[ $failures -eq 0 ]]; then echo "All checks passed."; else echo "$failures check(s) failed."; fi
exit $(( failures > 0 ))
