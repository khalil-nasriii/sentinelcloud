{{- define "hr.name" -}}hr-api{{- end -}}
{{- define "hr.db" -}}hr-db{{- end -}}
{{- define "hr.labels" -}}
app.kubernetes.io/name: hr-api
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/part-of: sentinelcloud
app.kubernetes.io/managed-by: {{ .Release.Service }}
sentinelcloud.io/env: {{ .Values.env }}
{{- end -}}
{{- define "hr.selector" -}}
app.kubernetes.io/name: hr-api
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
{{- define "hr.image" -}}
{{- if not .Values.image.tag }}{{ fail "image.tag is required (git SHA)" }}{{ end -}}
{{- if eq .Values.image.tag "latest" }}{{ fail "image.tag must not be 'latest'" }}{{ end -}}
{{ .Values.image.repository }}:{{ .Values.image.tag }}
{{- end -}}
{{- define "hr.containerSecurity" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
runAsNonRoot: true
capabilities:
  drop: [ALL]
seccompProfile:
  type: RuntimeDefault
{{- end -}}
{{- define "hr.env" -}}
- name: FORWARDED_ALLOW_IPS   # trust X-Forwarded-For only from these peers (Traefik lives in the pod network)
  value: {{ .Values.proxy.trustedCIDRs | quote }}
- name: HR_ENV
  value: {{ .Values.env | quote }}
- name: HR_AUTH_MODE
  value: {{ .Values.auth.mode | quote }}
- name: HR_OIDC_AUDIENCE
  value: {{ .Values.auth.audience | quote }}
- name: HR_OIDC_ISSUER
  value: {{ .Values.auth.oidc.issuer | quote }}
- name: HR_OIDC_JWKS_URL
  value: {{ .Values.auth.oidc.jwksUrl | quote }}
{{- if eq .Values.auth.mode "dev-jwt" }}
- name: HR_DEV_JWT_PUBLIC_KEY_FILE
  value: /etc/hr-auth/public.pem
{{- end }}
- name: HR_DATABASE_URL
  valueFrom:
    secretKeyRef:
      name: {{ include "hr.db" . }}-app   # created by CloudNativePG; moves to Vault in M5
      key: uri
{{- end -}}
