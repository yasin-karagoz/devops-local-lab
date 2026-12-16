output "cluster_name" {
  description = "Name of the Kind cluster"
  value       = kind_cluster.this.name
}

output "kubeconfig_path" {
  description = "Path to the kubeconfig file for the Kind cluster (export KUBECONFIG=...)"
  value       = kind_cluster.this.kubeconfig_path
}

output "kubeconfig" {
  description = "Kubeconfig content for the Kind cluster"
  value       = kind_cluster.this.kubeconfig
  sensitive   = true
}

output "node_count" {
  description = "Total number of nodes (control-plane + workers)"
  value       = 1 + var.worker_count
}

output "registry_url" {
  description = "Local Docker registry URL (push images here)"
  value       = local.registry_host_address
}

output "registry_container_name" {
  description = "Name of the local registry Docker container"
  value       = docker_container.registry.name
}

output "migration_ports" {
  description = "Host ports reserved for a second ingress controller during migrations"
  value = {
    http  = var.migration_http_port
    https = var.migration_https_port
  }
}
