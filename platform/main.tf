terraform {
  required_version = ">= 1.9.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }
}

# Read the kubeconfig path from the cluster stage's state, so nothing depends on
# where the repo is checked out. Override with var.kubeconfig_path if needed.
data "terraform_remote_state" "cluster" {
  count   = var.kubeconfig_path == null ? 1 : 0
  backend = "local"

  config = {
    path = "${path.module}/../cluster/terraform.tfstate"
  }
}

locals {
  kubeconfig_path = coalesce(var.kubeconfig_path, try(data.terraform_remote_state.cluster[0].outputs.kubeconfig_path, null))

  # Wrapper charts live in this repo, next to this folder
  charts_dir = "${path.module}/../charts"

  # Ingress migration (docs/ingress-migration.md):
  #   nginx   → ingress-nginx on 80/443 (starting point)
  #   both    → ingress-nginx on 80/443, Traefik on the migration ports, serving the same Ingresses
  #   traefik → Traefik on 80/443, ingress-nginx removed
  nginx_enabled   = var.ingress_mode != "traefik"
  traefik_enabled = var.ingress_mode != "nginx"
  traefik_ports   = var.ingress_mode == "traefik" ? { http = 80, https = 443 } : var.migration_ports
}

provider "helm" {
  kubernetes = {
    config_path = local.kubeconfig_path
  }
}

# --- 1. Ingress classes and controllers ---
# The IngressClass objects have their own release, so a controller can be removed
# without deleting the class its Ingresses point at.
resource "helm_release" "ingress_classes" {
  name             = "ingress-classes"
  chart            = "${local.charts_dir}/ingress-classes"
  namespace        = "ingress-system"
  create_namespace = true
  timeout          = 60
}

# Gateway API CRDs (standard channel). Installed in every mode: the API exists in
# the cluster even when no controller implements it yet.
resource "helm_release" "gateway_api_crds" {
  name             = "gateway-api-crds"
  chart            = "${local.charts_dir}/gateway-api-crds"
  namespace        = "ingress-system"
  create_namespace = true
  timeout          = 120
}

resource "helm_release" "nginx_ingress" {
  count = local.nginx_enabled ? 1 : 0

  name              = "nginx-ingress"
  chart             = "${local.charts_dir}/nginx-ingress"
  namespace         = "ingress-nginx"
  create_namespace  = true
  dependency_update = true
  timeout           = 300

  depends_on = [helm_release.ingress_classes]
}

# No dependency on nginx_ingress on purpose: when switching modes, Terraform removes
# one controller and moves the other at the same time, so the hostPorts are freed
# while the new pods are waiting for them.
resource "helm_release" "traefik" {
  count = local.traefik_enabled ? 1 : 0

  name              = "traefik"
  chart             = "${local.charts_dir}/traefik"
  namespace         = "traefik"
  create_namespace  = true
  dependency_update = true
  timeout           = 300

  set = [
    { name = "traefik.ports.web.hostPort", value = tostring(local.traefik_ports.http) },
    { name = "traefik.ports.websecure.hostPort", value = tostring(local.traefik_ports.https) },
  ]

  # Needs the Gateway API CRDs (it creates a GatewayClass and a Gateway) and
  # cert-manager's local CA (it requests the Gateway's certificate).
  depends_on = [helm_release.ingress_classes, helm_release.gateway_api_crds, helm_release.cluster_issuers]
}

# --- 2. cert-manager ---
# CRDs are installed by the chart (crds.enabled: true in values.yaml).
resource "helm_release" "cert_manager" {
  name              = "cert-manager"
  chart             = "${local.charts_dir}/cert-manager"
  namespace         = "cert-manager"
  create_namespace  = true
  dependency_update = true
  timeout           = 300
}

# --- 3. Local certificate authority ---
# A self-signed root CA plus the `local-ca` ClusterIssuer. Managed by Helm, so it is
# tracked in state and removed by `terraform destroy`.
resource "helm_release" "cluster_issuers" {
  name      = "cluster-issuers"
  chart     = "${local.charts_dir}/cluster-issuers"
  namespace = "cert-manager"
  timeout   = 120

  depends_on = [helm_release.cert_manager]
}

# --- 4. Argo CD ---
resource "helm_release" "argocd" {
  name              = "argocd"
  chart             = "${local.charts_dir}/argocd"
  namespace         = "argocd"
  create_namespace  = true
  dependency_update = true
  timeout           = 600

  depends_on = [helm_release.nginx_ingress, helm_release.traefik, helm_release.cluster_issuers]
}

# --- 5. Monitoring: Prometheus, Grafana, Alertmanager ---
resource "helm_release" "kube_prometheus_stack" {
  count = var.install_monitoring ? 1 : 0

  name              = "kube-prometheus-stack"
  chart             = "${local.charts_dir}/kube-prometheus-stack"
  namespace         = "monitoring"
  create_namespace  = true
  dependency_update = true
  timeout           = 900

  depends_on = [helm_release.nginx_ingress, helm_release.traefik, helm_release.cluster_issuers]
}

# --- 6. Demo app: the same app exposed with Ingress and with Gateway API ---
# docs/ingress-vs-gateway-api.md. The HTTPRoutes need a Gateway implementation,
# so they are enabled only when Traefik is installed.
resource "helm_release" "demo_app" {
  count = var.install_demo ? 1 : 0

  name             = "demo-app"
  chart            = "${local.charts_dir}/demo-app"
  namespace        = "demo"
  create_namespace = true
  timeout          = 300

  set = [
    { name = "gateway.enabled", value = tostring(local.traefik_enabled) },
    { name = "gateway.httpsPort", value = tostring(local.traefik_ports.https) },
  ]

  depends_on = [helm_release.nginx_ingress, helm_release.traefik, helm_release.cluster_issuers]
}
