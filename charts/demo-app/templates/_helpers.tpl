{{- define "demo-app.labels" -}}
app.kubernetes.io/part-of: demo-app
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}
