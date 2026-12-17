#!/usr/bin/env bash
# Phase 4 proofs, after "make app-deploy" (tunnel open, KUBECONFIG set by the Makefile):
#   - replicas spread over the three zones, probes and resource limits in place;
#   - autoscaler reading the CPU, disruption budgets, rolling update without removal;
#   - Secrets created by the Sealed Secrets controller from the committed values;
#   and the application answering in HTTPS on its public name.
# Usage: scripts/app-check.sh <preprod|prod>
set -uo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod>}"
KUBECTL="${KUBECTL:-kubectl}"
k() { "$KUBECTL" --namespace app "$@"; }
failures=0
check() { # check <description> <command...>
  local description=$1; shift
  if "$@" >/dev/null 2>&1; then echo "OK    $description"; else echo "FAIL  $description"; failures=$((failures + 1)); fi
}
section() { printf '\n== %s\n' "$1"; }

host=$(k get ingress logistics -o jsonpath='{.spec.rules[0].host}' 2>/dev/null)
[[ -n "$host" ]] || { echo "Release not found: make app-deploy ENV=$ENV_NAME (with make tunnel open)"; exit 2; }
date -Iseconds

section "Pods and zones (HA3)"
zone_of_node() { "$KUBECTL" get node "$1" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}'; }
printf '%-40s %-10s %-22s %s\n' POD READY NODE ZONE
while read -r pod ready node; do
  printf '%-40s %-10s %-22s %s\n' "$pod" "$ready" "$node" "$(zone_of_node "$node")"
done < <(k get pods -l 'app.kubernetes.io/component in (server)' -o \
  jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.containerStatuses[0].ready}{" "}{.spec.nodeName}{"\n"}{end}')
while read -r pod node; do
  printf '%-40s %-10s %-22s %s\n' "$pod" "-" "$node" "$(zone_of_node "$node")"
done < <(k get pods -l cnpg.io/cluster=logistics-db -o \
  jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{"\n"}{end}')

zones() { # number of distinct zones of the ready pods of a component
  k get pods -l "app.kubernetes.io/name=$1,app.kubernetes.io/component=server" \
    --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' |
    while read -r node; do zone_of_node "$node"; echo; done | sort -u | grep -c .
}
for c in api front; do
  check "$c: ready replicas in at least 2 zones ($(zones "$c") zones)" test "$(zones "$c")" -ge 2
done
check "database: 3 instances, one per zone" test "$(k get pods -l cnpg.io/cluster=logistics-db -o \
  jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | while read -r n; do zone_of_node "$n"; echo; done | sort -u | grep -c .)" -eq 3

section "Probes, limits and update strategy (HA4, HA9)"
for c in api front; do
  k get deployment "$c" -o jsonpath="{'$c'}: liveness={.spec.template.spec.containers[0].livenessProbe.httpGet.path} readiness={.spec.template.spec.containers[0].readinessProbe.httpGet.path} limits={.spec.template.spec.containers[0].resources.limits} maxUnavailable={.spec.strategy.rollingUpdate.maxUnavailable} maxSurge={.spec.strategy.rollingUpdate.maxSurge}{'\n'}"
  check "$c: maxUnavailable is 0" test "$(k get deployment "$c" -o jsonpath='{.spec.strategy.rollingUpdate.maxUnavailable}')" = 0
  check "$c: readiness probe and memory limit set" test -n "$(k get deployment "$c" -o jsonpath='{.spec.template.spec.containers[0].readinessProbe.httpGet.path}{.spec.template.spec.containers[0].resources.limits.memory}')"
done

section "Autoscaler and disruption budgets (HA5, HA9)"
k get hpa,pdb
check "autoscaler reads the CPU of the API (metrics-server)" \
  test -n "$(k get hpa api -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}')"
"$KUBECTL" top pods --namespace app 2>/dev/null || echo "(kubectl top: metrics not available yet)"
for c in api front; do
  check "$c: one disruption allowed at most while 2 replicas run" \
    test "$(k get pdb "$c" -o jsonpath='{.spec.minAvailable}')" -ge 1
done

section "Sealed secrets (SEC5)"
k get sealedsecrets
for s in logistics-db-credentials logistics-api; do
  check "Secret $s created by the controller" \
    test "$(k get secret "$s" -o jsonpath='{.metadata.ownerReferences[0].kind}')" = SealedSecret
done

section "Database (CloudNativePG)"
k get clusters.postgresql.cnpg.io logistics-db \
  -o jsonpath='{.metadata.name}: {.status.phase}, primary {.status.currentPrimary}, {.status.readyInstances}/{.spec.instances} ready{"\n"}'
check "database cluster healthy" test "$(k get clusters.postgresql.cnpg.io logistics-db -o jsonpath='{.status.phase}')" = "Cluster in healthy state"

section "Application in HTTPS (BF4)"
k get certificate
# The staging issuer is not trusted by the workstation: its certificate is accepted
# here only to check the routes; the browser proof uses letsencrypt-production.
issuer=$(k get ingress logistics -o jsonpath='{.metadata.annotations.cert-manager\.io/cluster-issuer}')
curl_opts=(--silent --show-error --max-time 10)
[[ "$issuer" == letsencrypt-production ]] || curl_opts+=(--insecure)
echo "https://$host/api/version -> $(curl "${curl_opts[@]}" "https://$host/api/version")"
check "front answers in HTTPS" curl "${curl_opts[@]}" --fail -o /dev/null "https://$host/"
check "HTTP redirects to HTTPS" test "$(curl --silent --max-time 10 -o /dev/null -w '%{http_code}' "http://$host/")" = 301
# /metrics and /healthz of the API are not routed: the front answers with its page.
check "API metrics are not published" bash -c "! curl ${curl_opts[*]} https://$host/metrics | grep -q http_request_duration"
if [[ "$ENV_NAME" == preprod ]]; then
  check "test parcel LGT000000042 found" curl "${curl_opts[@]}" --fail -o /dev/null "https://$host/api/parcels/LGT000000042"
fi

printf '\n%s\n' "$([[ $failures -eq 0 ]] && echo "All checks passed." || echo "$failures check(s) failed.")"
exit $(( failures > 0 ))
