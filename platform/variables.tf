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
