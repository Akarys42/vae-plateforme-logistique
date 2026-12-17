#!/usr/bin/env bash
# Point-in-time restore test (SLO4, SLO5), after "make app-deploy" (tunnel open,
# KUBECONFIG set by the Makefile). Nothing is changed in the application tables.
#
#   1. Two markers are written in the production-like database, in a schema of their own
#      (ops.restore_markers): one before the target time T, one after it.
#   2. The current WAL segment is closed and its archiving in S3 is timed (RPO).
#   3. A new cluster is restored from S3 to T in the isolated namespace "restore" and the
#      time until it is ready is measured (RTO, objective 30 minutes).
#   4. The restored database must hold the first marker, not the second, and the same
#      number of parcels and events as the source at T.
#   5. The restored cluster is deleted (volume included), unless KEEP=true.
#
# Usage: scripts/db-restore-test.sh <preprod|prod> [keep: true|false]
set -euo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod> [true|false]}"
KEEP="${2:-false}"
KUBECTL="${KUBECTL:-kubectl}"
SOURCE_NS=app
SOURCE=logistics-db
OBJECT_STORE=logistics-db-backups
RESTORE_NS=restore
RESTORE=logistics-db-restore
PLUGIN=barman-cloud.cloudnative-pg.io
RTO_SECONDS=1800
RPO_SECONDS=300
RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)

ks() { "$KUBECTL" --namespace "$SOURCE_NS" "$@"; }
kr() { "$KUBECTL" --namespace "$RESTORE_NS" "$@"; }
sql() { # sql <namespace> <pod> <query>: local socket of the postgres container
  "$KUBECTL" --namespace "$1" exec "$2" --container postgres -- psql --dbname logistics \
    --no-psqlrc --tuples-only --no-align --set ON_ERROR_STOP=1 --command "$3"
}
log() { printf '%s  %s\n' "$(date -u +%H:%M:%S)" "$*"; }
fail() { log "FAIL  $*"; exit 1; }

echo "== Point-in-time restore test, $ENV_NAME, run $RUN_ID"

# --- Preconditions --------------------------------------------------------------------
primary=$(ks get cluster "$SOURCE" -o jsonpath='{.status.currentPrimary}' 2>/dev/null) ||
  fail "cluster $SOURCE not found (make app-deploy ENV=$ENV_NAME, with make tunnel open)"
"$KUBECTL" get namespace "$RESTORE_NS" >/dev/null 2>&1 ||
  fail "namespace $RESTORE_NS missing: make platform ENV=$ENV_NAME"
[[ "$(ks get cluster "$SOURCE" -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")].status}')" == True ]] ||
  fail "WAL archiving is not working on $SOURCE (make db-check ENV=$ENV_NAME)"
backups=$(ks get backups -o jsonpath='{range .items[*]}{.spec.cluster.name}{" "}{.status.phase}{"\n"}{end}')
grep -q "^$SOURCE completed" <<<"$backups" ||
  fail "no completed base backup of $SOURCE yet: make db-backup ENV=$ENV_NAME"
log "source primary: $primary, completed base backups: $(grep -c "^$SOURCE completed" <<<"$backups")"

# --- 1. Markers around the target time ---------------------------------------------------
sql "$SOURCE_NS" "$primary" "CREATE SCHEMA IF NOT EXISTS ops;
  CREATE TABLE IF NOT EXISTS ops.restore_markers (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    label text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp());
  INSERT INTO ops.restore_markers (label) VALUES ('before-$RUN_ID');" >/dev/null
sleep 2
# Target time and source counts read in the same statement, between the two markers.
IFS='|' read -r target parcels events < <(sql "$SOURCE_NS" "$primary" \
  "SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"'),
     (SELECT count(*) FROM public.parcels), (SELECT count(*) FROM public.parcel_events)")
sleep 2
sql "$SOURCE_NS" "$primary" "INSERT INTO ops.restore_markers (label) VALUES ('after-$RUN_ID');" >/dev/null
log "target time T = $target (source at T: $parcels parcels, $events events)"

# --- 2. Archiving of the WAL holding T (RPO) -----------------------------------------------
switched_at=$(date +%s)
segment=$(sql "$SOURCE_NS" "$primary" "SELECT pg_walfile_name(pg_switch_wal())")
log "WAL segment closed: $segment, waiting for its archiving in S3"
archived=""
for _ in $(seq 150); do
  last=$(sql "$SOURCE_NS" "$primary" "SELECT coalesce(last_archived_wal, '') FROM pg_stat_archiver")
  if [[ -n "$last" && ! "$last" < "$segment" ]]; then archived=$(date +%s); break; fi
  sleep 2
done
[[ -n "$archived" ]] || fail "segment $segment not archived after 5 minutes"
archive_delay=$((archived - switched_at))
log "segment archived in ${archive_delay} s (RPO objective: ${RPO_SECONDS} s; archive_timeout bounds the wait)"

# --- 3. Restore into the isolated namespace -----------------------------------------------
if kr get cluster "$RESTORE" >/dev/null 2>&1; then
  log "deleting the previous restored cluster"
  kr delete cluster "$RESTORE" --wait=true --timeout=5m
fi
destination=$(ks get objectstores.barmancloud.cnpg.io "$OBJECT_STORE" -o jsonpath='{.spec.configuration.destinationPath}')
region=$(ks get objectstores.barmancloud.cnpg.io "$OBJECT_STORE" -o \
  jsonpath='{.spec.instanceSidecarConfiguration.env[?(@.name=="AWS_DEFAULT_REGION")].value}')
image=$(ks get cluster "$SOURCE" -o jsonpath='{.status.image}')
# Archive folder of the source: its name, or another one after a disaster recovery.
server=$(ks get cluster "$SOURCE" -o jsonpath='{.spec.plugins[?(@.isWALArchiver==true)].parameters.serverName}')
server=${server:-$SOURCE}
size=$(ks get cluster "$SOURCE" -o jsonpath='{.spec.storage.size}')
storage_class=$(ks get cluster "$SOURCE" -o jsonpath='{.spec.storage.storageClass}')
max_connections=$(sql "$SOURCE_NS" "$primary" "SHOW max_connections")

started=$(date +%s)
log "restore started from $destination/$server"
kr apply --filename - <<YAML
# Read-only use of the backups of $SOURCE: this object store has no retention policy and
# the restored cluster archives nothing (no WAL archiver plugin).
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: $OBJECT_STORE
spec:
  configuration:
    destinationPath: "$destination"
    s3Credentials:
      inheritFromIAMRole: true
  instanceSidecarConfiguration:
    env:
      - name: AWS_DEFAULT_REGION
        value: "${region:-eu-west-3}"
---
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: $RESTORE
  labels:
    vae-ambre-bertucci.eu/restore-run: "$RUN_ID"
spec:
  instances: 1
  ${image:+imageName: "$image"}
  storage:
    size: $size
    storageClass: $storage_class
  resources:
    requests: { cpu: 100m, memory: 256Mi }
    limits: { cpu: "1", memory: 512Mi }
  postgresql:
    parameters:
      # A restore needs at least the max_connections of the source.
      max_connections: "$max_connections"
      shared_buffers: 64MB
  bootstrap:
    recovery:
      source: origin
      database: logistics
      owner: logistics
      recoveryTarget:
        targetTime: "$target"
  externalClusters:
    - name: origin
      plugin:
        name: $PLUGIN
        parameters:
          barmanObjectName: $OBJECT_STORE
          serverName: $server
  enableSuperuserAccess: false
YAML
kr wait cluster "$RESTORE" --for=condition=Ready --timeout="${RTO_SECONDS}s" ||
  fail "restored cluster not ready after ${RTO_SECONDS} s (kubectl -n $RESTORE_NS get pods,cluster; logs of the full-recovery job)"
duration=$(($(date +%s) - started))
log "restored cluster ready in ${duration} s (RTO objective: ${RTO_SECONDS} s)"

# --- 4. Checks on the restored data --------------------------------------------------------
restored=$(kr get cluster "$RESTORE" -o jsonpath='{.status.currentPrimary}')
markers=$(sql "$RESTORE_NS" "$restored" "SELECT string_agg(label, ' ') FROM ops.restore_markers WHERE label LIKE '%-$RUN_ID'")
IFS='|' read -r restored_parcels restored_events < <(sql "$RESTORE_NS" "$restored" \
  "SELECT (SELECT count(*) FROM public.parcels), (SELECT count(*) FROM public.parcel_events)")
log "restored markers: ${markers:-none}; $restored_parcels parcels, $restored_events events"

# Each test reports its result instead of stopping the script.
set +e
failures=0
result() { # result <description> <exit code of the test>
  if [[ $2 -eq 0 ]]; then log "OK    $1"; else log "FAIL  $1"; failures=$((failures + 1)); fi
}
[[ " $markers " == *" before-$RUN_ID "* ]]; result "marker written before T present" $?
[[ " $markers " != *" after-$RUN_ID "* ]]; result "marker written after T absent (stopped at T)" $?
[[ "$restored_parcels|$restored_events" == "$parcels|$events" ]]; result "same parcels and events as the source at T" $?
(( duration < RTO_SECONDS )); result "restore time ${duration} s under ${RTO_SECONDS} s (SLO5)" $?
(( archive_delay < RPO_SECONDS )); result "WAL archived in ${archive_delay} s, under ${RPO_SECONDS} s (SLO4)" $?

set -e

# --- 5. Clean-up ---------------------------------------------------------------------------
if [[ "$KEEP" == true ]]; then
  log "restored cluster kept: kubectl -n $RESTORE_NS exec -it $restored -c postgres -- psql logistics"
  log "delete it with: kubectl -n $RESTORE_NS delete cluster $RESTORE objectstore $OBJECT_STORE"
else
  kr delete cluster "$RESTORE" --wait=true --timeout=5m >/dev/null
  kr delete objectstores.barmancloud.cnpg.io "$OBJECT_STORE" --ignore-not-found >/dev/null
  log "restored cluster and its volume deleted"
fi

echo
echo "Summary: T=$target  RPO observed=${archive_delay}s  RTO measured=${duration}s  failures=$failures"
exit $(( failures > 0 ))
