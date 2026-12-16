output "argocd_url" {
  description = "Argo CD UI"
  value       = "https://argocd.localhost"
}

output "grafana_url" {
  description = "Grafana UI (null when monitoring is not installed)"
  value       = var.install_monitoring ? "https://grafana.localhost" : null
}

output "prometheus_url" {
  description = "Prometheus UI (null when monitoring is not installed)"
  value       = var.install_monitoring ? "https://prometheus.localhost" : null
}

output "argocd_initial_password_cmd" {
  description = "Command that prints the initial Argo CD admin password"
  value       = "kubectl --kubeconfig=${local.kubeconfig_path} -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
}

output "ca_certificate_cmd" {
  description = "Command that saves the lab's root CA certificate to local-ca.crt (trust it once to remove browser warnings)"
  value       = "kubectl --kubeconfig=${local.kubeconfig_path} -n cert-manager get secret local-ca-root -o jsonpath='{.data.ca\\.crt}' | base64 -d > local-ca.crt"
}

output "ingress_mode" {
  description = "Current ingress mode"
  value       = var.ingress_mode
}

output "traefik_https_port" {
  description = "Host port where Traefik serves HTTPS (null when Traefik is not installed)"
  value       = local.traefik_enabled ? local.traefik_ports.https : null
}

output "traefik_http_port" {
  description = "Host port where Traefik serves HTTP (null when Traefik is not installed)"
  value       = local.traefik_enabled ? local.traefik_ports.http : null
}

output "demo_urls" {
  description = "Demo app URLs (Ingress always; Gateway API when Traefik is installed)"
  value = var.install_demo ? {
    ingress = "https://ingress-demo.localhost"
    gateway = local.traefik_enabled ? "https://gateway-demo.localhost${local.traefik_ports.https == 443 ? "" : ":${local.traefik_ports.https}"}" : null
  } : null
}

output "gitops_applications" {
  description = "Argo CD Applications the root app creates (the smoke test waits for each)"
  value = concat(
    var.install_monitoring ? ["monitoring", "slo"] : [],
    var.install_demo ? ["demo-app"] : [],
    var.install_policies ? ["kyverno", "policies"] : [],
    var.install_mesh ? ["istio-base", "istiod", "istio-cni", "ztunnel", "mesh-demo"] : [],
    var.install_channels ? [for f in sort(fileset("${path.module}/../gitops/channels", "*.yaml")) : "channel-${trimsuffix(f, ".yaml")}"] : [],
  )
}

output "gitops_source" {
  description = "Where Argo CD syncs from"
  value       = "${var.gitops_repo_url}@${var.gitops_revision}"
}
