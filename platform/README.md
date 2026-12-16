# Project 02 — Platform Stack

Installs the full platform stack onto the Kind cluster created in project 01.

## What it installs

| Release | Namespace | Purpose |
|---|---|---|
| nginx-ingress | ingress-nginx | HTTP/HTTPS ingress controller (DaemonSet + hostPort) |
| cert-manager | cert-manager | TLS certificate management |
| selfsigned-issuer | cluster-wide | Self-signed CA for local TLS |
| argocd | argocd | GitOps controller |
| kube-prometheus-stack | monitoring | Prometheus + Grafana + Alertmanager |

## Prerequisites

- Project 01 applied and cluster running
- `kubectl` available in PATH
- helm-charts repo cloned locally

## Quick start

```bash
cd projects/02-platform-stack

# If your helm-charts repo is not at ~/personal/helm-charts/charts, override it:
# export TF_VAR_helm_charts_path="/your/path/helm-charts/charts"

terraform init
terraform apply
```

## Access the UIs

Add these to `/etc/hosts` (one-time):

```
127.0.0.1 argocd.localhost
127.0.0.1 grafana.localhost
127.0.0.1 prometheus.localhost
```

Then open in browser:

| Service | URL | Credentials |
|---|---|---|
| ArgoCD | https://argocd.localhost | admin / see below |
| Grafana | https://grafana.localhost | admin / admin |
| Prometheus | https://prometheus.localhost | — |

Get the ArgoCD initial password:

```bash
kubectl --kubeconfig=../01-local-k8s-cluster/local-k8s-config \
  get secret argocd-initial-admin-secret \
  -n argocd \
  -o jsonpath='{.data.password}' | base64 -d
```

## Variables

| Name | Default | Description |
|---|---|---|
| `kubeconfig_path` | `../01-local-k8s-cluster/local-k8s-config` | Path to kubeconfig from project 01 |
| `helm_charts_path` | `~/personal/helm-charts/charts` | Path to helm-charts wrapper charts |

## Teardown

```bash
terraform destroy
```

This removes all Helm releases and namespaces. The Kind cluster (project 01) is unaffected.
