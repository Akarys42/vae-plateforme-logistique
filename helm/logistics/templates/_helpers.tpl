{{/* Common labels. app.kubernetes.io/name (front or api) is set by each component:
     the NetworkPolicies of phase 3 select the pods with it. */}}
{{- define "logistics.baseLabels" -}}
app.kubernetes.io/part-of: logistics
app.kubernetes.io/version: {{ .Values.global.imageTag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}

{{- define "logistics.labels" -}}
{{ include "logistics.baseLabels" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* Selector of a component: never changes between versions. */}}
{{- define "logistics.selector" -}}
app.kubernetes.io/name: {{ .component }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: server
{{- end }}

{{/* Full image reference: <registry>/<repository>:<tag>. */}}
{{- define "logistics.image" -}}
{{- $registry := required "global.imageRegistry is required (ECR registry)" .root.Values.global.imageRegistry -}}
{{- $tag := required "global.imageTag is required (Git commit of the images)" .root.Values.global.imageTag -}}
{{- printf "%s/%s:%s" $registry .repository $tag -}}
{{- end }}

{{/* Pod security: "restricted" Pod Security Standard of the app namespace. */}}
{{- define "logistics.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: {{ .uid }}
runAsGroup: {{ .uid }}
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "logistics.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: [ALL]
{{- end }}

{{/* Spreading over the zones, then the nodes (HA3). matchLabelKeys: during a rolling
     update, only the pods of the same version count. */}}
{{- define "logistics.topologySpread" -}}
{{- $t := .root.Values.topologySpread -}}
- topologyKey: topology.kubernetes.io/zone
  maxSkew: {{ $t.zone.maxSkew }}
  whenUnsatisfiable: {{ $t.zone.whenUnsatisfiable }}
  labelSelector:
    matchLabels:
      {{- include "logistics.selector" . | nindent 6 }}
  matchLabelKeys: [pod-template-hash]
- topologyKey: kubernetes.io/hostname
  maxSkew: {{ $t.node.maxSkew }}
  whenUnsatisfiable: {{ $t.node.whenUnsatisfiable }}
  labelSelector:
    matchLabels:
      {{- include "logistics.selector" . | nindent 6 }}
  matchLabelKeys: [pod-template-hash]
{{- end }}

{{/* Database connection of the API and of the Jobs: TLS checked against the CA of the
     CloudNativePG cluster, credentials from the sealed secret. */}}
{{- define "logistics.databaseEnv" -}}
- name: PGHOST
  value: {{ .Values.database.clusterName }}-rw
- name: PGPORT
  value: "5432"
- name: PGDATABASE
  value: {{ .Values.database.name }}
- name: PGUSER
  valueFrom:
    secretKeyRef: { name: {{ .Values.sealedSecrets.databaseCredentialsName }}, key: username }
- name: PGPASSWORD
  valueFrom:
    secretKeyRef: { name: {{ .Values.sealedSecrets.databaseCredentialsName }}, key: password }
- name: DB_SSL_CA_FILE
  value: /etc/logistics/database-ca/ca.crt
{{- end }}

{{- define "logistics.databaseCaVolume" -}}
- name: database-ca
  secret:
    secretName: {{ .Values.database.caSecretName }}
    # The CA secret also holds the CA private key: only the certificate is mounted.
    items:
      - { key: ca.crt, path: ca.crt }
    defaultMode: 0444
{{- end }}

{{- define "logistics.databaseCaMount" -}}
- name: database-ca
  mountPath: /etc/logistics/database-ca
  readOnly: true
{{- end }}

{{/* Memory quantity in MiB ("256Mi" -> 256, "1Gi" -> 1024). */}}
{{- define "logistics.memoryMi" -}}
{{- $q := toString . -}}
{{- if hasSuffix "Gi" $q -}}{{ mul (trimSuffix "Gi" $q | int) 1024 }}
{{- else if hasSuffix "Mi" $q -}}{{ trimSuffix "Mi" $q | int }}
{{- else -}}{{ fail (printf "memory limit %s: use Mi or Gi" $q) }}
{{- end -}}
{{- end }}
