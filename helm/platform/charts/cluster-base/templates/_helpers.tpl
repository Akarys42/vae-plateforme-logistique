{{/*
Egress of the PostgreSQL pods to their backups (phase 5), for the app and restore
namespaces: S3 in HTTPS (S3 gateway endpoint of the VPC: public S3 addresses, outside the
private ranges), and the temporary credentials of the node IAM role (instance metadata,
IMDSv2) used by the Barman Cloud sidecar instead of an access key.
*/}}
{{- define "cluster-base.backupEgress" -}}
- to:
    - ipBlock:
        cidr: 0.0.0.0/0
        except:
          - {{ .Values.vpcCidr }}
          - {{ .Values.podCidr }}
  ports:
    - { protocol: TCP, port: 443 }
- to:
    - ipBlock:
        cidr: {{ .Values.instanceMetadataCidr }}
  ports:
    - { protocol: TCP, port: 80 }
{{- end }}

{{/* Pods of a namespace, by name: namespaceSelector of a NetworkPolicy peer. */}}
{{- define "cluster-base.namespace" -}}
namespaceSelector:
  matchLabels:
    kubernetes.io/metadata.name: {{ . }}
{{- end }}
