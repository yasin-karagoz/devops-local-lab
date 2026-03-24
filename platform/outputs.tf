output "argocd_url" {
  description = "ArgoCD UI URL (add argocd.localhost to /etc/hosts if needed)"
  value       = "https://argocd.localhost"
}

output "grafana_url" {
  description = "Grafana UI URL"
  value       = "https://grafana.localhost"
}

output "prometheus_url" {
  description = "Prometheus UI URL"
  value       = "https://prometheus.localhost"
}

output "argocd_initial_password_cmd" {
  description = "Command to get the initial ArgoCD admin password"
  value       = "kubectl --kubeconfig=${var.kubeconfig_path} get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}' | base64 -d"
}
