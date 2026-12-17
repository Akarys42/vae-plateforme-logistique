#!/usr/bin/env bash
# Phase 3 proofs, after "make platform" (tunnel open, KUBECONFIG set by the Makefile):
#   - Pod Security Standards: a privileged pod is refused in the app namespace;
#   - NetworkPolicies: the "api" pod reaches a fake database (a web server labelled like
#        the PostgreSQL pods) on port 5432, another pod of the namespace is refused;
#   - storage: a volume claim gets an encrypted gp3 EBS volume;
#   - HTTPS: a page served by NGINX Ingress with a Let's Encrypt certificate.
# The test objects (label vae.check=true) are deleted at the end, unless KEEP=true (to look
# at the certificate in a browser). ISSUER=letsencrypt-production for a trusted one.
# Usage: scripts/platform-check.sh <preprod|prod> [issuer] [keep]
set -uo pipefail

ENV_NAME="${1:?Usage: $0 <preprod|prod> [issuer] [keep]}"
ISSUER="${2:-letsencrypt-staging}"
KEEP="${3:-false}"
KUBECTL="${KUBECTL:-kubectl}"
NAMESPACE=app
HOST="check.$ENV_NAME.vae-ambre-bertucci.eu"
BUSYBOX_IMAGE=docker.io/library/busybox:1.37
WEB_IMAGE=docker.io/nginxinc/nginx-unprivileged:1.29-alpine
DATABASE_PORT=5432
k() { "$KUBECTL" --namespace "$NAMESPACE" "$@"; }
failures=0
result() { # result <OK|FAIL> <text>
  echo "$1  $2"
  [[ "$1" == OK ]] || failures=$((failures + 1))
}
section() { printf '\n== %s\n' "$1"; }

k get serviceaccount api >/dev/null 2>&1 ||
  { echo "Platform not installed: make platform ENV=$ENV_NAME (with make tunnel open)"; exit 2; }
date -Iseconds

# --- Test objects, all compliant with the "restricted" level of the namespace --------------
# test_pod <name> <labels (JSON)> <command>
test_pod() {
  cat <<YAML
---
apiVersion: v1
kind: Pod
metadata:
  name: $1
  namespace: $NAMESPACE
  labels: $2
spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 65534, fsGroup: 65534, seccompProfile: { type: RuntimeDefault } }
  terminationGracePeriodSeconds: 1
  containers:
    - name: main
      image: $BUSYBOX_IMAGE
      command: [sh, -c, "$3"]
      securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 5m, memory: 8Mi }, limits: { memory: 32Mi } }
YAML
}
manifest() {
  test_pod check-database '{ vae.check: "true", cnpg.io/cluster: logistics-db }' \
    "mkdir -p /tmp/www && echo database-reached > /tmp/www/index.html && httpd -f -p $DATABASE_PORT -h /tmp/www"
  test_pod check-api '{ vae.check: "true", app.kubernetes.io/name: api }' "sleep 3600"
  test_pod check-intruder '{ vae.check: "true", app.kubernetes.io/name: intruder }' "sleep 3600"
  # Storage: a gp3 volume created by the EBS CSI driver in the zone of the pod.
  test_pod check-volume '{ vae.check: "true" }' "date > /data/written-at && sleep 3600" | sed '$d'
  cat <<YAML
      resources: { requests: { cpu: 5m, memory: 8Mi }, limits: { memory: 32Mi } }
      volumeMounts: [{ name: data, mountPath: /data }]
  volumes: [{ name: data, persistentVolumeClaim: { claimName: check-volume } }]
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: check-volume, namespace: $NAMESPACE, labels: { vae.check: "true" } }
spec:
  accessModes: [ReadWriteOnce]
  resources: { requests: { storage: 1Gi } }
---
# HTTPS: a web page behind the ingress controller, with a Let's Encrypt certificate.
apiVersion: v1
kind: Pod
metadata:
  name: check-web
  namespace: $NAMESPACE
  labels: { vae.check: "true", app.kubernetes.io/name: front }
spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 101, seccompProfile: { type: RuntimeDefault } }
  terminationGracePeriodSeconds: 1
  containers:
    - name: main
      image: $WEB_IMAGE
      ports: [{ name: http, containerPort: 8080 }]
      securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 5m, memory: 16Mi }, limits: { memory: 64Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: check-web, namespace: $NAMESPACE, labels: { vae.check: "true" } }
spec:
  selector: { app.kubernetes.io/name: front, vae.check: "true" }
  ports: [{ name: http, port: 80, targetPort: http }]
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: check-web
  namespace: $NAMESPACE
  labels: { vae.check: "true" }
  annotations:
    cert-manager.io/cluster-issuer: $ISSUER
    acme.cert-manager.io/http01-edit-in-place: "true"
spec:
  ingressClassName: nginx
  tls: [{ hosts: [$HOST], secretName: check-web-tls }]
  rules:
    - host: $HOST
      http:
        paths:
          - { path: /, pathType: Prefix, backend: { service: { name: check-web, port: { name: http } } } }
YAML
}

cleanup() {
  if [[ "$KEEP" == true ]]; then
    echo; echo "Test objects kept (KEEP=true): https://$HOST/ ; run again without KEEP to delete them."
  else
    manifest | "$KUBECTL" delete --ignore-not-found --wait=true --filename - >/dev/null
  fi
}
trap cleanup EXIT

section "1. Pod Security Standards"
pss=$(k run check-privileged --image="$BUSYBOX_IMAGE" --restart=Never --dry-run=server \
  --overrides='{"spec":{"containers":[{"name":"check-privileged","image":"'"$BUSYBOX_IMAGE"'","securityContext":{"privileged":true}}]}}' 2>&1)
if grep -q 'violates PodSecurity' <<<"$pss"; then
  result OK "privileged pod refused: $(grep -o 'violates PodSecurity[^:]*' <<<"$pss" | head -1)"
else
  result FAIL "privileged pod not refused: $pss"
fi

manifest | "$KUBECTL" apply --filename - >/dev/null || { echo "Could not create the test objects"; exit 1; }
k wait pod --selector vae.check=true --for condition=Ready --timeout 300s >/dev/null ||
  result FAIL "test pods not ready within 5 minutes"

section "2. NetworkPolicies"
database_ip=$(k get pod check-database -o jsonpath='{.status.podIP}')
from_api=$(k exec check-api -- wget -q -O - -T 5 "http://$database_ip:$DATABASE_PORT/" 2>&1)
if [[ "$from_api" == *database-reached* ]]; then
  result OK "api -> database $DATABASE_PORT allowed (api-to-database, database)"
else
  result FAIL "api -> database refused: $from_api"
fi
from_intruder=$(k exec check-intruder -- wget -q -O - -T 5 "http://$database_ip:$DATABASE_PORT/" 2>/dev/null || true)
if [[ "$from_intruder" == *database-reached* ]]; then
  result FAIL "intruder -> database allowed"
else
  result OK "intruder -> database refused (default-deny-all)"
fi

section "3. Storage"
claim=$(k get pvc check-volume -o jsonpath='{.spec.storageClassName}/{.spec.volumeName}')
volume=$("$KUBECTL" get pv "${claim#*/}" \
  -o jsonpath='{.spec.csi.volumeHandle}/{.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]}' 2>/dev/null)
parameters=$("$KUBECTL" get storageclass "${claim%%/*}" -o jsonpath='{.parameters}' 2>/dev/null)
if [[ "$volume" == vol-* && "$parameters" == *'"encrypted":"true"'* ]]; then
  result OK "class ${claim%%/*} $parameters, EBS volume/zone $volume"
else
  result FAIL "volume not created: claim $claim, volume $volume, class $parameters"
fi

section "4. HTTPS"
# The Certificate is created by cert-manager shortly after the Ingress.
for _ in 1 2 3; do k get certificate check-web-tls >/dev/null 2>&1 && break; sleep 10; done
if k wait certificate check-web-tls --for condition=Ready --timeout 300s >/dev/null; then
  k get secret check-web-tls -o jsonpath='{.data.tls\.crt}' | base64 -d |
    openssl x509 -noout -issuer -subject -enddate | sed 's/^/      /'
  curl_options=(-s -o /dev/null -w '%{http_code}')
  [[ "$ISSUER" == letsencrypt-production ]] || curl_options+=(--insecure)
  status=""
  for _ in $(seq 12); do
    status=$(curl "${curl_options[@]}" "https://$HOST/") && [[ "$status" == 200 ]] && break
    sleep 10
  done
  if [[ "$status" == 200 ]]; then
    result OK "https://$HOST/ -> HTTP 200 ($ISSUER)"
  else
    result FAIL "https://$HOST/ -> HTTP ${status:-no answer}"
  fi
else
  result FAIL "certificate check-web-tls not issued within 5 minutes"
fi

printf '\n%s\n' "$([[ $failures -eq 0 ]] && echo "All checks passed." || echo "$failures check(s) failed.")"
[[ $failures -eq 0 ]]
