{{- define "kc.labels" -}}
app.kubernetes.io/name: keycloak
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: sentinelcloud
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}
{{- define "kc.selector" -}}
app.kubernetes.io/name: keycloak
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
{{- /* Keep platform workloads off the k3d server node (it is the tightest on memory). */ -}}
{{- define "kc.agentAffinity" -}}
nodeAffinity:
  requiredDuringSchedulingIgnoredDuringExecution:
    nodeSelectorTerms:
      - matchExpressions:
          - { key: node-role.kubernetes.io/control-plane, operator: DoesNotExist }
{{- end -}}
