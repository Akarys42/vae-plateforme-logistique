#!/usr/bin/env bash
# Phase 7 proofs, after "make platform" and "make app-deploy" (tunnel open, KUBECONFIG set
# by the Makefile):
#   - two Prometheus, two Grafana and three Alertmanager in different zones (HA1);
#   - every target answering: servers, Kubernetes, Ingress, API, PostgreSQL, probe;
#   - service level indicators and error budget, as recorded by Prometheus;
#   - alerts loaded, Alertmanager cluster complete, alerts currently firing.
# Prometheus and Alertmanager are queried from inside their pods (kubectl exec): no port
# is opened, no NetworkPolicy changed.
# Usage: scripts/monitoring-check.sh <preprod|prod>
set -uo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod>}"
KUBECTL="${KUBECTL:-kubectl}"
NAMESPACE=monitoring
PROMETHEUS_POD=prometheus-monitoring-0
ALERTMANAGER_POD=alertmanager-monitoring-0
k() { "$KUBECTL" --namespace "$NAMESPACE" "$@"; }
failures=0
check() { # check <description> <command...>
  local description=$1; shift
  if "$@" >/dev/null 2>&1; then echo "OK    $description"; else echo "FAIL  $description"; failures=$((failures + 1)); fi
}
section() { printf '\n== %s\n' "$1"; }

k get pod "$PROMETHEUS_POD" >/dev/null 2>&1 ||
  { echo "Monitoring not installed: make platform ENV=$ENV_NAME (with make tunnel open)"; exit 2; }
date -Iseconds

# HTTP API of Prometheus or Alertmanager, from the container itself (busybox wget).
prom() { k exec "$PROMETHEUS_POD" --container prometheus -- wget -qO- "http://localhost:9090/api/v1/$1"; }
am() { k exec "$ALERTMANAGER_POD" --container alertmanager -- wget -qO- "http://localhost:9093/api/v2/$1"; }
# Instant query, one line per series: labels then value.
query() {
  prom "query?query=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1")" |
    python3 -c '
import json, sys
for r in json.load(sys.stdin)["data"]["result"]:
    labels = ",".join(k + "=" + v for k, v in sorted(r["metric"].items()) if k != "__name__") or "-"
    print(labels, r["value"][1], sep="\t")'
}
value() { query "$1" | head -1 | cut -f2; }

section "Replicas and zones (HA1)"
zone_of_node() { "$KUBECTL" get node "$1" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}'; }
printf '%-44s %-8s %-22s %s\n' POD PHASE NODE ZONE
zones_of() { # zones_of <label selector>: number of distinct zones of its running pods
  k get pods -l "$1" --field-selector=status.phase=Running \
    -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' |
    while read -r node; do zone_of_node "$node"; echo; done | sort -u | grep -c .
}
for selector in app.kubernetes.io/name=prometheus app.kubernetes.io/name=alertmanager \
  app.kubernetes.io/name=grafana app.kubernetes.io/name=prometheus-blackbox-exporter; do
  while read -r pod phase node; do
    printf '%-44s %-8s %-22s %s\n' "$pod" "$phase" "$node" "$(zone_of_node "$node")"
  done < <(k get pods -l "$selector" -o \
    jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{" "}{.spec.nodeName}{"\n"}{end}')
done
check "Prometheus: 2 replicas in 2 zones" test "$(zones_of app.kubernetes.io/name=prometheus)" -eq 2
check "Alertmanager: 3 replicas in 3 zones" test "$(zones_of app.kubernetes.io/name=alertmanager)" -eq 3
check "Grafana: 2 replicas in 2 zones" test "$(zones_of app.kubernetes.io/name=grafana)" -eq 2
check "node exporter on the 6 Kubernetes nodes" \
  test "$(k get daemonset node-exporter -o jsonpath='{.status.numberReady}')" -eq 6

section "Targets (BF8)"
echo -e "JOB\tUP / TOTAL"
query 'sort(count by (job) (up))' | while IFS=$'\t' read -r labels total; do
  job=${labels#job=}
  up=$(value "sum(up{job=\"$job\"})")
  echo -e "$job\t$up / $total"
done
check "every target up" test "$(value 'count(up == 0) or vector(0)')" -eq 0
check "servers (node exporter)" test "$(value 'sum(up{job="node-exporter"})')" -ge 6
check "Kubernetes (API servers, kubelets, kube-state-metrics)" \
  test "$(value 'count(count by (job) (up{job=~"apiserver|kubelet|kube-state-metrics"} == 1))')" -eq 3
check "Ingress controllers" test "$(value 'sum(up{job=~".*ingress-controller"}) or vector(0)')" -ge 1
check "API replicas" test "$(value 'sum(up{job="api"}) or vector(0)')" -ge 2
check "PostgreSQL instances" test "$(value 'sum(cnpg_collector_up{namespace="app"}) or vector(0)')" -eq 3
check "external probe answering" test "$(value 'max(probe_success{service="logistics"}) or vector(0)')" -eq 1
echo "probe: $(value 'max(probe_http_status_code{service="logistics"})') in $(value 'max(probe_duration_seconds{service="logistics"})') s," \
  "every $(k get probe application -o jsonpath='{.spec.interval}')"

section "Service levels (SLO1, SLO2)"
for series in slo:probe_success:ratio_rate5m slo:probe_success:ratio_rate30d slo:error_budget:remaining_ratio \
  slo:error_budget:remaining_seconds slo:api_requests:rate5m slo:api_request_duration_seconds:p95_5m \
  slo:api_requests_errors:ratio_rate5m slo:api_requests_fast:ratio_rate5m; do
  printf '%-42s %s\n' "$series" "$(value "$series")"
done
check "recording rules loaded" test "$(prom rules | python3 -c '
import json, sys
print(sum(len(g["rules"]) for g in json.load(sys.stdin)["data"]["groups"] if g["name"].startswith("slo-")))')" -ge 16

section "Alerts"
check "8 alerts of the design loaded" test "$(prom rules | python3 -c '
import json, sys
print(sum(1 for g in json.load(sys.stdin)["data"]["groups"] if g["name"].startswith("vae-") for r in g["rules"] if r["type"] == "alerting"))')" -eq 8
check "Alertmanager cluster of 3 peers" test "$(am status | python3 -c 'import json, sys; print(len(json.load(sys.stdin)["cluster"]["peers"]))')" -eq 3
echo "Alerts firing (all rules, e-mailed when notify=email):"
am 'alerts?active=true&silenced=false&inhibited=false' | python3 -c '
import json, sys
alerts = json.load(sys.stdin)
for a in alerts:
    l = a["labels"]
    print("  %-9s %-32s notify=%-6s since %s" % (l.get("severity", "-"), l["alertname"], l.get("notify", "-"), a["startsAt"]))
print("  %d alert(s)" % len(alerts))'

printf '\n%s\n' "$([[ $failures -eq 0 ]] && echo "All checks passed." || echo "$failures check(s) failed.")"
exit $(( failures > 0 ))
