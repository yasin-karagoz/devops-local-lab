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
