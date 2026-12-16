# --- Local Docker registry ---
# Push images to localhost:<registry_port> from your machine; nodes pull them from the
# registry container over the Kind Docker network.

resource "docker_image" "registry" {
  name         = "registry:${var.registry_image_tag}"
  keep_locally = true
}

resource "docker_container" "registry" {
  name    = var.registry_name
  image   = docker_image.registry.image_id
  restart = "always"

  ports {
    internal = 5000
    external = var.registry_port
    ip       = "127.0.0.1"
  }

  # Join the network Kind created, so nodes can reach the registry by container name
  networks_advanced {
    name = "kind"
  }

  depends_on = [kind_cluster.this]
}

# Tell containerd on every node where localhost:<registry_port> really lives.
resource "null_resource" "registry_hosts_toml" {
  triggers = {
    cluster_id = kind_cluster.this.id
    registry   = docker_container.registry.id
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      dir="/etc/containerd/certs.d/${local.registry_host_address}"
      for node in $(docker ps --filter "label=io.x-k8s.kind.cluster=${var.cluster_name}" --format '{{.Names}}'); do
        docker exec "$node" mkdir -p "$dir"
        printf '[host."%s"]\n' "${local.registry_node_address}" | docker exec -i "$node" cp /dev/stdin "$dir/hosts.toml"
      done
    EOT
  }
}

# Documents the registry for tools that follow KEP-1755 (e.g. Tilt, Skaffold).
resource "kubernetes_config_map_v1" "local_registry_hosting" {
  metadata {
    name      = "local-registry-hosting"
    namespace = "kube-public"
  }

  data = {
    "localRegistryHosting.v1" = <<-EOT
      host: "${local.registry_host_address}"
      help: "https://kind.sigs.k8s.io/docs/user/local-registry/"
    EOT
  }
}
