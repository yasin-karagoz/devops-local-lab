{{- define "mesh-demo.container-hardening" -}}
securityContext:
  runAsNonRoot: true
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities: {drop: ["ALL"]}
{{- end }}

{{/* A curl pod that sleeps; tests exec into it. Args: dict "name" "ns" "ctx" */}}
{{- define "mesh-demo.client" -}}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .name }}
  namespace: {{ .ns }}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .name }}
  namespace: {{ .ns }}
spec:
  replicas: 1
  selector: {matchLabels: {app: {{ .name }}}}
  template:
    metadata: {labels: {app: {{ .name }}}}
    spec:
      serviceAccountName: {{ .name }}
      securityContext: {runAsUser: 65534}
      containers:
        - name: curl
          image: {{ .ctx.Values.images.client }}
          command: ["sleep", "infinity"]
          resources:
            requests: {cpu: 5m, memory: 16Mi}
            limits: {memory: 32Mi}
          {{- include "mesh-demo.container-hardening" . | nindent 10 }}
{{- end }}
