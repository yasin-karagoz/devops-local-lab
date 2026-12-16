terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kind = {
      source  = "tehcyx/kind"
      version = "~> 0.13"
    }
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 4.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.0"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
  }
}

provider "kind" {}

provider "docker" {}

# Talk to the new cluster using the credentials the Kind provider returns,
# not a kubeconfig file on disk.
provider "kubernetes" {
  host                   = kind_cluster.this.endpoint
  cluster_ca_certificate = kind_cluster.this.cluster_ca_certificate
  client_certificate     = kind_cluster.this.client_certificate
  client_key             = kind_cluster.this.client_key
}

locals {
  # Registry address as seen from your machine (docker push) and from the nodes (containerd pull)
  registry_host_address = "localhost:${var.registry_port}"
  registry_node_address = "http://${var.registry_name}:5000"
}

# --- Kind cluster ---
resource "kind_cluster" "this" {
  name           = var.cluster_name
  node_image     = var.node_image
  wait_for_ready = true

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    # Control-plane node: labelled for the ingress controller, with ports 80/443 mapped to the host
    node {
      role = "control-plane"

      kubeadm_config_patches = [
        <<-EOT
          kind: InitConfiguration
          nodeRegistration:
            kubeletExtraArgs:
              node-labels: "ingress-ready=true"
        EOT
      ]

      extra_port_mappings {
        container_port = 80
        host_port      = 80
        protocol       = "TCP"
      }

      extra_port_mappings {
        container_port = 443
        host_port      = 443
        protocol       = "TCP"
      }

      # Second lane for running a new ingress controller side by side with the
      # current one during a migration (see docs/ingress-migration.md)
      extra_port_mappings {
        container_port = var.migration_http_port
        host_port      = var.migration_http_port
        protocol       = "TCP"
      }

      extra_port_mappings {
        container_port = var.migration_https_port
        host_port      = var.migration_https_port
        protocol       = "TCP"
      }
    }

    dynamic "node" {
      for_each = range(var.worker_count)
      content {
        role = "worker"
      }
    }

    # containerd reads per-registry config from /etc/containerd/certs.d/<host>/hosts.toml.
    # The old `registry.mirrors` style does not work with containerd 2.x in current node images.
    containerd_config_patches = [
      <<-EOT
        [plugins."io.containerd.grpc.v1.cri".registry]
          config_path = "/etc/containerd/certs.d"
      EOT
    ]
  }
}
