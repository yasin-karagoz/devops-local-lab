variable "kubeconfig_path" {
  description = "Path to the kubeconfig file (output from project 01)"
  type        = string
  default     = "../01-local-k8s-cluster/local-k8s-config"
}

variable "helm_charts_path" {
  description = "Absolute path to the helm-charts repo on your machine"
  type        = string
  # Override this if your helm-charts repo is in a different location
  default     = "~/personal/helm-charts/charts"
}
