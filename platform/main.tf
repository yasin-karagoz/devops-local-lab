terraform {
  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.13"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }
  required_version = ">= 1.5.0"
}

provider "helm" {
  kubernetes {
    config_path = var.kubeconfig_path
  }
}

# --- 1. nginx-ingress ---
# Must be first — cert-manager HTTP01 challenges and ArgoCD ingress depend on it
resource "helm_release" "nginx_ingress" {
  name             = "nginx-ingress"
  chart            = "${pathexpand(var.helm_charts_path)}/nginx-ingress"
  namespace        = "ingress-nginx"
  create_namespace = true

  timeout = 300
}

# --- 2. cert-manager ---
# CRDs are installed via values.yaml (crds.enabled: true)
resource "helm_release" "cert_manager" {
  name             = "cert-manager"
  chart            = "${pathexpand(var.helm_charts_path)}/cert-manager"
  namespace        = "cert-manager"
  create_namespace = true

  timeout = 300

  depends_on = [helm_release.nginx_ingress]
}

# --- 3. ClusterIssuer (selfsigned) ---
# Wait for cert-manager pods to be ready, then apply the ClusterIssuer
resource "null_resource" "cluster_issuer" {
  provisioner "local-exec" {
    command = <<-EOF
      kubectl --kubeconfig=${pathexpand(var.kubeconfig_path)} \
        wait --for=condition=ready pod \
        -l app=cert-manager \
        -n cert-manager \
        --timeout=120s

      kubectl --kubeconfig=${pathexpand(var.kubeconfig_path)} apply -f - <<YAML
      apiVersion: cert-manager.io/v1
      kind: ClusterIssuer
      metadata:
        name: selfsigned-issuer
      spec:
        selfSigned: {}
      YAML
    EOF
  }

  depends_on = [helm_release.cert_manager]
}

# --- 4. ArgoCD ---
# Ingress uses cert-manager annotation → needs ClusterIssuer to exist first
resource "helm_release" "argocd" {
  name             = "argocd"
  chart            = "${pathexpand(var.helm_charts_path)}/argocd"
  namespace        = "argocd"
  create_namespace = true

  timeout = 300

  depends_on = [null_resource.cluster_issuer]
}

# --- 5. kube-prometheus-stack ---
# Prometheus + Grafana + Alertmanager
resource "helm_release" "kube_prometheus_stack" {
  name             = "kube-prometheus-stack"
  chart            = "${pathexpand(var.helm_charts_path)}/kube-prometheus-stack"
  namespace        = "monitoring"
  create_namespace = true

  timeout = 600

  depends_on = [null_resource.cluster_issuer]
}
