# cluster/ — Kind cluster + local registry

Terraform that creates a multi-node [Kind](https://kind.sigs.k8s.io/) cluster and a local image registry. Everything else in the lab runs on top of it.

```bash
make cluster                 # from the repo root
# or
terraform -chdir=cluster init && terraform -chdir=cluster apply

export KUBECONFIG=$(terraform -chdir=cluster output -raw kubeconfig_path)
kubectl get nodes
```

```
NAME                      STATUS   ROLES           VERSION
local-k8s-control-plane   Ready    control-plane   v1.37.0
local-k8s-worker          Ready    <none>          v1.37.0
local-k8s-worker2         Ready    <none>          v1.37.0
```

## What it creates

| Resource | Details |
|---|---|
| Kind cluster | 1 control-plane (labelled `ingress-ready=true`, ports 80/443 **and 8080/8443** mapped to the host) + `worker_count` workers |
| Registry | `registry:3` container, published on `127.0.0.1:5001`, attached to the `kind` Docker network |
| containerd config | `/etc/containerd/certs.d/localhost:5001/hosts.toml` on every node, pointing at the registry container |
| ConfigMap | `kube-public/local-registry-hosting` ([KEP-1755](https://github.com/kubernetes/enhancements/tree/master/keps/sig-cluster-lifecycle/generic/1755-communicating-a-local-registry)) so tools can discover the registry |

## Variables

| Name | Default | Description |
|---|---|---|
| `cluster_name` | `local-k8s` | Kind cluster name |
| `node_image` | `kindest/node:v1.37.0@sha256:…` | Node image, pinned by digest to the Kind release the provider bundles |
| `worker_count` | `2` | Worker nodes (0–5). `0` = single-node lite profile |
| `registry_name` | `local-registry` | Registry container name |
| `registry_port` | `5001` | Registry port on the host |
| `registry_image_tag` | `3` | Registry image tag |
| `migration_http_port` / `migration_https_port` | `8080` / `8443` | Extra ports for running a second ingress controller during a migration |

## Outputs

| Name | Description |
|---|---|
| `kubeconfig_path` | Kubeconfig file for the cluster |
| `cluster_name` | Cluster name |
| `node_count` | Control-plane + workers (used by the smoke test) |
| `registry_url` | `localhost:5001` |
| `registry_container_name` | Registry container name |

## How the registry works

- **From your machine** you push to `localhost:5001`.
- **From the nodes**, containerd looks up `localhost:5001` in `hosts.toml` and pulls from `http://local-registry:5000` over the Kind network.
- So the same image name (`localhost:5001/app:1.0`) works in `docker push` and in pod specs.

## Teardown

```bash
make down
```

Removes the cluster and the registry container. The registry image stays cached locally.
