#!/usr/bin/env bash
# Offline checks of the monitoring code (phase 7), run by "make lint-monitoring" and by
# the platform pipeline: no cluster needed.
#   - promtool check rules: syntax of the service level rules and of the alerts;
#   - promtool test rules: unit tests (alert delays, error budget, thresholds);
#   - dashboards: valid JSON, unique uid, and every PromQL query parsed by promtool.
# Usage: scripts/monitoring-lint.sh   (promtool in the PATH, or PROMTOOL=/path/promtool)
set -euo pipefail

PROMTOOL="${PROMTOOL:-promtool}"
ROLE_FILES="helm/platform/charts/monitoring-config/files"
command -v "$PROMTOOL" >/dev/null || {
  echo "promtool not found: https://github.com/prometheus/prometheus/releases (prometheus-*.tar.gz)" >&2
  exit 2
}

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

echo "== Rules"
"$PROMTOOL" check rules "$ROLE_FILES/rules/slo.yaml" "$ROLE_FILES/rules/alerts.yaml"

echo "== Rule unit tests"
(cd "$ROLE_FILES/rules" && "$PROMTOOL" test rules tests.yaml)

echo "== Dashboards"
# Each query becomes a recording rule of a temporary file: promtool parses it as PromQL.
python3 - "$work_dir/dashboard-queries.yaml" "$ROLE_FILES"/dashboards/*.json <<'PYTHON'
import json, sys
out, files = sys.argv[1], sys.argv[2:]
rules, uids = [], {}
def panels(items):
    for p in items:
        yield p
        yield from panels(p.get("panels", []))
for path in files:
    with open(path, encoding="utf-8") as f:
        dashboard = json.load(f)
    uid = dashboard["uid"]
    if uid in uids:
        sys.exit(f"{path}: uid {uid} already used by {uids[uid]}")
    uids[uid] = path
    count = 0
    for panel in panels(dashboard["panels"]):
        for target in panel.get("targets", []):
            rules.append({"record": f"dashboard:query:{len(rules)}", "expr": target["expr"]})
            count += 1
    print(f"{path}: {dashboard['title']!r}, {count} queries")
with open(out, "w") as f:
    json.dump({"groups": [{"name": "dashboards", "rules": rules}]}, f)
PYTHON
"$PROMTOOL" check rules "$work_dir/dashboard-queries.yaml"
