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
}

provider "helm" {
  kubernetes = {
    config_path = local.kubeconfig_path
  }
}

# --- 1. Ingress controller ---
# First: every UI below is exposed through it.
resource "helm_release" "nginx_ingress" {
  name              = "nginx-ingress"
  chart             = "${local.charts_dir}/nginx-ingress"
  namespace         = "ingress-nginx"
  create_namespace  = true
  dependency_update = true
  timeout           = 300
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

  depends_on = [helm_release.nginx_ingress, helm_release.cluster_issuers]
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

  depends_on = [helm_release.nginx_ingress, helm_release.cluster_issuers]
}
