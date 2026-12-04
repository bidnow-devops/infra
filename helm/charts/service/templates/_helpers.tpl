{{- define "service.name" -}}
{{- required "component is required (frontend or backend)" .Values.component -}}
{{- end -}}

{{- define "service.labels" -}}
app.kubernetes.io/name: {{ include "service.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: app
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- with .Values.release }}
app.example.com/release: {{ . | quote }}
{{- end }}
{{- end -}}

{{- define "service.selectorLabels" -}}
app.kubernetes.io/name: {{ include "service.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "service.image" -}}
{{- $repo := required "image.repository is required" .Values.image.repository -}}
{{- $digest := required "image.digest is required (sha256:...)" .Values.image.digest -}}
{{- if not (hasPrefix "sha256:" $digest) -}}
{{- fail "image.digest must start with sha256:" -}}
{{- end -}}
{{- printf "%s@%s" $repo $digest -}}
{{- end -}}

{{- define "service.dbSecretName" -}}
{{- printf "%s-db" (include "service.name" .) -}}
{{- end -}}

{{- define "service.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 10001
runAsGroup: 10001
fsGroup: 10001
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{- define "service.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end -}}

{{- define "service.env" -}}
{{- range $k, $v := .Values.env }}
- name: {{ $k }}
  value: {{ $v | quote }}
{{- end }}
{{- if .Values.db.enabled }}
- name: DB_HOST
  value: {{ required "db.host is required when db.enabled" .Values.db.host | quote }}
- name: DB_PORT
  value: {{ .Values.db.port | quote }}
- name: DB_NAME
  value: {{ .Values.db.name | quote }}
- name: DB_SSLMODE
  value: "require"
- name: DB_USER
  valueFrom:
    secretKeyRef:
      name: {{ include "service.dbSecretName" . }}
      key: username
- name: DB_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "service.dbSecretName" . }}
      key: password
{{- end }}
{{- end -}}

{{- define "service.egressRules" -}}
{{- with .Values.networkPolicy.egress }}
{{ toYaml . }}
{{- end }}
{{- if .Values.networkPolicy.allowHttpsEgress }}
- ports:
    - protocol: TCP
      port: 443
{{- end }}
{{- end -}}
