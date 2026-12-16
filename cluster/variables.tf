variable "cluster_name" {
  description = "Name of the Kind cluster"
  type        = string
  default     = "local-k8s"
}

variable "node_image" {
  description = "Kind node image. Pinned by digest to the image built for the Kind release the provider bundles (kind v0.33.0)."
  type        = string
  default     = "kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5"
}

variable "worker_count" {
  description = "Number of worker nodes. Use 0 for the lite profile (single node)."
  type        = number
  default     = 2

  validation {
    condition     = var.worker_count >= 0 && var.worker_count <= 5
    error_message = "worker_count must be between 0 and 5."
  }
}

variable "registry_name" {
  description = "Name of the local Docker registry container"
  type        = string
  default     = "local-registry"
}

variable "registry_port" {
  description = "Host port for the local Docker registry"
  type        = number
  default     = 5001
}

variable "registry_image_tag" {
  description = "Tag of the registry image (distribution/registry)"
  type        = string
  default     = "3"
}

variable "migration_http_port" {
  description = "Extra host port mapped to the control-plane for a second ingress controller (HTTP) during migrations"
  type        = number
  default     = 8080
}

variable "migration_https_port" {
  description = "Extra host port mapped to the control-plane for a second ingress controller (HTTPS) during migrations"
  type        = number
  default     = 8443
}
