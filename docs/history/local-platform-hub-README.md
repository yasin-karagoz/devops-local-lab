# local-platform-hub

> Build a production-grade DevOps platform on your laptop — no cloud account required.

This repo is the home of the **DevOps Local Lab** platform series. Each project in `projects/` is a self-contained, working piece of infrastructure that you deploy locally using Terraform, Helm, and Kubernetes. The projects are designed to be done in order — each one builds on the last.

---

## What you are building

A fully local DevOps platform that mirrors what a real platform engineering team maintains in production:

```
┌─────────────────────────────────────────────────────────────┐
│                     local-platform-hub                      │
│                                                             │
│  Project 01: Kind cluster + local registry                  │
│      ↓                                                      │
│  Project 02: nginx-ingress + cert-manager + ArgoCD          │
│              + Prometheus + Grafana                         │
│      ↓                                                      │
│  Project 03: GitOps — ArgoCD watches helm-charts repo       │
│      ↓                                                      │
│  Project 04: Observability — dashboards, alerting, runbooks │
└─────────────────────────────────────────────────────────────┘
```

By the end, you have a platform that:
- Runs entirely on your machine (Docker Desktop + Kind)
- Has HTTPS with self-signed certificates (cert-manager)
- Deploys apps automatically from Git (ArgoCD GitOps)
- Monitors everything with dashboards and alerts (Prometheus + Grafana)
- Uses the same tools and patterns as production cloud platforms

---

## Repository structure

```
local-platform-hub/
├── projects/
│   ├── 01-local-k8s-cluster/   ← Terraform: Kind cluster + local Docker registry
│   └── 02-platform-stack/      ← Terraform: nginx, cert-manager, ArgoCD, monitoring
└── README.md
```

---

## Related repositories

This repo is one part of a multi-repo setup. Here is how they all fit together:

| Repository | Purpose | Used by |
|---|---|---|
| `local-platform-hub` | Platform projects (this repo) | You run these to build the platform |
| `helm-charts` | Wrapper Helm charts for platform tools | Terraform (project 02) + ArgoCD (project 03) |
| `terraform-infrastructure-examples` | Standalone Terraform examples for learning | Independent — Docker Desktop + GCP GKE |

```
local-platform-hub (projects)
    └── deploys from → helm-charts (wrapper charts)
                            └── wraps → official Helm charts
                                        (argo-cd, ingress-nginx, cert-manager, kube-prometheus-stack)
```

---

## Prerequisites

You need these installed before starting:

| Tool | Purpose | Install |
|---|---|---|
| Docker Desktop | Runs Kubernetes nodes as containers | [docs.docker.com](https://docs.docker.com/desktop/) |
| `kind` | Creates the local Kubernetes cluster | `brew install kind` |
| `terraform` | Provisions infrastructure as code | `brew install terraform` |
| `kubectl` | Talks to the Kubernetes cluster | `brew install kubectl` |
| `helm` | Installs Kubernetes applications | `brew install helm` |

Docker Desktop must be running before you apply any Terraform.

---

## Getting started

### Step 1 — Clone the repos

```bash
git clone git@github.com:yasin-karagoz/local-platform-hub.git ~/personal/local-platform-hub
git clone git@github.com:yasin-karagoz/helm-charts.git        ~/personal/helm-charts
```

### Step 2 — Project 01: Create the cluster

```bash
cd ~/personal/local-platform-hub/projects/01-local-k8s-cluster

terraform init
terraform apply

# Export kubeconfig
export KUBECONFIG=$(terraform output -raw kubeconfig_path)

kubectl get nodes
```

Expected output:
```
NAME                          STATUS   ROLES           AGE
local-k8s-control-plane       Ready    control-plane   1m
local-k8s-worker              Ready    <none>          1m
local-k8s-worker2             Ready    <none>          1m
```

### Step 3 — Project 02: Install the platform stack

```bash
cd ~/personal/local-platform-hub/projects/02-platform-stack

terraform init
terraform apply
```

This installs (in order):
1. **nginx-ingress** — routes HTTP/HTTPS traffic into the cluster
2. **cert-manager** — manages TLS certificates automatically
3. **selfsigned-issuer** — self-signed CA for local HTTPS
4. **ArgoCD** — GitOps controller that deploys from Git
5. **kube-prometheus-stack** — Prometheus + Grafana + Alertmanager

### Step 4 — Access the UIs

Add these to `/etc/hosts` (one-time setup):

```bash
echo "127.0.0.1 argocd.localhost grafana.localhost prometheus.localhost" | sudo tee -a /etc/hosts
```

| Service | URL | Credentials |
|---|---|---|
| ArgoCD | https://argocd.localhost | admin / see below |
| Grafana | https://grafana.localhost | admin / admin |
| Prometheus | https://prometheus.localhost | — |

Get the ArgoCD admin password:

```bash
kubectl get secret argocd-initial-admin-secret \
  -n argocd \
  -o jsonpath='{.data.password}' | base64 -d
```

---

## Design decisions

**Why Kind?**
Kind (Kubernetes IN Docker) runs real Kubernetes nodes as Docker containers. It is free, fast to spin up, and behaves like a real cluster. No VMs required.

**Why a local Docker registry?**
The cluster nodes need to pull images. Instead of pushing to Docker Hub every time, a local registry on `localhost:5001` lets you push once and pull instantly — no internet needed.

**Why wrapper Helm charts?**
Each chart in `helm-charts` wraps an official upstream chart as a dependency. You only override what you need in `values.yaml`. This means you get upstream security patches for free by bumping the chart version — no copy-paste maintenance.

**Why ArgoCD for GitOps?**
ArgoCD watches a Git repo and automatically applies changes to the cluster. This is how platform teams deploy in production. Learning it locally means the concepts transfer directly to cloud environments.

**Why cert-manager v1.15.5 (not latest)?**
The Kind cluster runs Kubernetes v1.29.2. cert-manager v1.16+ requires Kubernetes v1.30 for `selectableFields` support. v1.15.5 is the last version fully compatible with v1.29.2.

---

## Teardown

To destroy everything:

```bash
# Remove platform stack first
cd projects/02-platform-stack && terraform destroy

# Then destroy the cluster
cd ../01-local-k8s-cluster && terraform destroy
```
