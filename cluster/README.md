# Project 01 — Local Kubernetes Cluster

Provisions a multi-node [Kind](https://kind.sigs.k8s.io/) (Kubernetes IN Docker) cluster with a local Docker registry using Terraform. This is the foundation everything else in the platform builds on.

---

## What you get

```
kind-local-k8s-control-plane   ← labelled ingress-ready, ports 80/443 mapped to your Mac
kind-local-k8s-worker
kind-local-k8s-worker2

localhost:5001                  ← local Docker registry
                                   push images here, cluster pulls from here instantly
```

The control-plane node has ports 80 and 443 mapped to your Mac. This is how nginx-ingress (project 02) routes browser traffic into the cluster — no LoadBalancer required.

---

## Prerequisites

Docker Desktop must be running.

```bash
brew install kind terraform kubectl
```

---

## Usage

```bash
cd projects/01-local-k8s-cluster

terraform init
terraform apply

# Export kubeconfig
export KUBECONFIG=$(terraform output -raw kubeconfig_path)

# Verify
kubectl get nodes
```

Expected output:
```
NAME                          STATUS   ROLES           AGE
local-k8s-control-plane       Ready    control-plane   1m
local-k8s-worker              Ready    <none>          1m
local-k8s-worker2             Ready    <none>          1m
```

### Use the local registry

```bash
# Build and push to the local registry
docker build -t localhost:5001/my-app:latest .
docker push localhost:5001/my-app:latest

# Reference it in a Kubernetes manifest
# image: localhost:5001/my-app:latest
```

The registry is reachable from within the cluster at `local-registry:5000` (the container name on the Kind network). Your Mac reaches it at `localhost:5001`.

---

## Variables

| Name | Default | Description |
|---|---|---|
| `cluster_name` | `local-k8s` | Kind cluster name |
| `kubernetes_version` | `v1.29.2` | Kubernetes node image tag |
| `worker_count` | `2` | Number of worker nodes |
| `registry_name` | `local-registry` | Docker container name for the registry |
| `registry_port` | `5001` | Host port for the registry on your Mac |

---

## Outputs

| Name | Description |
|---|---|
| `kubeconfig_path` | Path to the kubeconfig file (use with `export KUBECONFIG=...`) |
| `registry_url` | Local registry URL — `localhost:5001` |
| `cluster_name` | Name of the Kind cluster |

---

## How it works

**Kind cluster**
Terraform uses the `tehcyx/kind` provider to create a Kind cluster. The cluster config sets up:
- 1 control-plane node with ports 80/443 mapped to the host and the `ingress-ready=true` label
- N worker nodes (default: 2)
- containerd mirror config so nodes know to pull `localhost:5001` images from the registry container

**Local registry**
A `registry:2` Docker container runs on your Mac and is connected to the Kind Docker network. This means cluster nodes can reach it directly by container name.

**Why `null_resource` for the network connection?**
The `kreuzwerker/docker` Terraform provider does not have a `docker_network_connect` resource. Instead, a `null_resource` with `local-exec` runs `docker network connect kind local-registry` after both the cluster and registry are created.

---

## Teardown

```bash
terraform destroy
```

This removes the Kind cluster and registry container. Your kubeconfig entry will be left behind — remove it manually with:

```bash
kubectl config delete-context kind-local-k8s
```
