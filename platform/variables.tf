variable "kubeconfig_path" {
  description = "Path to the cluster kubeconfig. Leave null to read it from ../cluster/terraform.tfstate."
  type        = string
  default     = null
}

variable "install_monitoring" {
  description = "Install kube-prometheus-stack (Prometheus, Grafana, Alertmanager). Set false for the lite profile."
  type        = bool
  default     = true
}

variable "ingress_mode" {
  description = "Which ingress controller serves traffic: nginx (start), both (side by side), traefik (after cutover)"
  type        = string
  default     = "nginx"

  validation {
    condition     = contains(["nginx", "both", "traefik"], var.ingress_mode)
    error_message = "ingress_mode must be one of: nginx, both, traefik."
  }
}

variable "migration_ports" {
  description = "Host ports Traefik uses while running side by side with ingress-nginx (must match the cluster's migration ports)"
  type = object({
    http  = number
    https = number
  })
  default = {
    http  = 8080
    https = 8443
  }
}

variable "install_demo" {
  description = "Install the demo app (Ingress vs Gateway API comparison)"
  type        = bool
  default     = true
}

variable "install_channels" {
  description = "Deploy the release-channels demo (one app per file in gitops/channels)"
  type        = bool
  default     = true
}

variable "gitops_repo_url" {
  description = "Git repository Argo CD syncs from. Point it at your fork to try your own changes"
  type        = string
  default     = "https://github.com/yasin-karagoz/devops-local-lab.git"
}

variable "gitops_revision" {
  description = "Branch, tag or commit Argo CD syncs (CI sets it to the branch under test)"
  type        = string
  default     = "main"
}

variable "install_policies" {
  description = "Install Kyverno and the supply-chain policies (signature verification, workload rules)"
  type        = bool
  default     = true
}

variable "install_mesh" {
  description = "Install Istio in ambient mode and the service-mesh demo (needs about 1.5 GB more memory)"
  type        = bool
  default     = false
}
