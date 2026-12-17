#!/usr/bin/env bash
# End-to-end alert test (SLO3, C10): measure the delay between an outage and the alert e-mail.
#   1. outage: the API is scaled to 0 replicas (the probe gets a 5xx from the ingress
#      controller; front and database keep running);
#   2. the script notes when Alertmanager receives the ApplicationUnreachable alert;
#   3. you press Enter as soon as the e-mail arrives: the full delay is measured;
#   4. the API is scaled back, the autoscaler takes over again, the alert resolves.
# The API comes back in any case, even if the script is interrupted.
# Usage: scripts/alert-test.sh <preprod|prod>
set -uo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod>}"
KUBECTL="${KUBECTL:-kubectl}"
ALERT=ApplicationUnreachable
OBJECTIVE=120 # SLO3, seconds
REPLICAS=2
TIMEOUT=600
am() {
  "$KUBECTL" --namespace monitoring exec alertmanager-monitoring-0 --container alertmanager -- \
    wget -qO- "http://localhost:9093/api/v2/alerts?active=true&silenced=false&inhibited=false&filter=alertname%3D%22$ALERT%22"
}
firing() { [[ "$(am | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))')" -gt 0 ]]; }
now() { date +%s; }
stamp() { date -d "@$1" -Iseconds; }

"$KUBECTL" --namespace app get deployment api >/dev/null 2>&1 ||
  { echo "API not deployed: make app-deploy ENV=$ENV_NAME (with make tunnel open)"; exit 2; }
if firing; then echo "$ALERT is already firing: fix the application first."; exit 2; fi

restore() {
  echo "Restoring the API ($REPLICAS replicas, the autoscaler takes over)..."
  "$KUBECTL" --namespace app scale deployment api --replicas="$REPLICAS" >/dev/null
  "$KUBECTL" --namespace app rollout status deployment api --timeout=5m
}
trap restore EXIT

read -r -p "Stop the API of $ENV_NAME to trigger $ALERT? [y/N] " answer
[[ "$answer" == y ]] || { trap - EXIT; exit 1; }

# Scaling to 0 also suspends the autoscaler (it never scales from 0).
outage=$(now)
"$KUBECTL" --namespace app scale deployment api --replicas=0 >/dev/null
echo "$(stamp "$outage")  outage: API scaled to 0"

alerted=""
while (( $(now) - outage < TIMEOUT )); do
  if firing; then alerted=$(now); break; fi
  sleep 5
done
[[ -n "$alerted" ]] || { echo "No alert after $TIMEOUT s: check the rules and the probe (make monitoring-check)."; exit 1; }
echo "$(stamp "$alerted")  alert received by Alertmanager: $((alerted - outage)) s after the outage"

read -r -t "$TIMEOUT" -p "Press Enter as soon as the e-mail arrives... " _ || true
mailed=$(now)
echo "$(stamp "$mailed")  e-mail received (Enter pressed): $((mailed - outage)) s after the outage"

trap - EXIT
restore
resolved=""
while (( $(now) - mailed < TIMEOUT )); do
  if ! firing; then resolved=$(now); break; fi
  sleep 5
done
[[ -n "$resolved" ]] && echo "$(stamp "$resolved")  alert resolved (a RÉSOLU e-mail follows)"

delay=$((mailed - outage))
printf '\nOutage to e-mail: %s s (SLO3: under %s s) -> %s\n' "$delay" "$OBJECTIVE" \
  "$([[ $delay -lt $OBJECTIVE ]] && echo met || echo MISSED)"
echo "Keep the e-mail (its headers give the exact sending time) with this log."
