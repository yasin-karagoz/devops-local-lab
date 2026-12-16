{{/* Ingress controller Service the synthetic checks connect to */}}
{{- define "slo.ingressService" -}}
{{- if eq .Values.ingressMode "traefik" -}}
{{ .Values.ingressServices.traefik }}
{{- else -}}
{{ .Values.ingressServices.nginx }}
{{- end -}}
{{- end -}}

{{/* Error budget as a PromQL expression, e.g. (1 - 0.99) */}}
{{- define "slo.budget" -}}
(1 - {{ .Values.objective }})
{{- end -}}
