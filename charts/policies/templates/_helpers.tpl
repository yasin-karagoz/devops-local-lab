{{- define "policies.match" -}}
matchConstraints:
  namespaceSelector:
    matchLabels:
      {{ .Values.enforcedLabel.key }}: {{ .Values.enforcedLabel.value | quote }}
  resourceRules:
    - apiGroups: [""]
      apiVersions: ["v1"]
      operations: ["CREATE", "UPDATE"]
      resources: ["pods"]
{{- end }}
