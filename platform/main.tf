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

# --- 5. Hand over to Argo CD ---
# Terraform creates one root Application (app of apps). Argo CD then installs and keeps
# in sync everything under gitops/apps from Git: monitoring, the demo app and the
# release channels. Terraform passes the cluster facts it owns (ingress mode, ports).
# docs/gitops.md
resource "helm_release" "argocd_root" {
  name      = "argocd-root"
  chart     = "${local.charts_dir}/argocd-root"
  namespace = "argocd"
  timeout   = 120

  set = [
    { name = "repoURL", value = var.gitops_repo_url },
    { name = "revision", value = var.gitops_revision },
    { name = "cluster.ingressMode", value = var.ingress_mode },
    { name = "cluster.traefikHttpsPort", value = tostring(local.traefik_ports.https) },
    { name = "apps.monitoring", value = tostring(var.install_monitoring) },
    { name = "apps.demo", value = tostring(var.install_demo) },
    { name = "apps.channels", value = tostring(var.install_channels) },
    { name = "apps.policies", value = tostring(var.install_policies) },
    { name = "apps.mesh", value = tostring(var.install_mesh) },
  ]

  depends_on = [helm_release.argocd]
}

# Monitoring and the demo app used to be Helm releases here. Forget them without
# uninstalling; Argo CD adopts the same objects. On an older lab, `make reset` is cleaner.
removed {
  from = helm_release.kube_prometheus_stack
  lifecycle {
    destroy = false
  }
}

removed {
  from = helm_release.demo_app
  lifecycle {
    destroy = false
  }
}
