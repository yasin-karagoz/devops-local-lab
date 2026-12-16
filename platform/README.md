# platform/ — Platform stack

Terraform that installs the wrapper charts from [`../charts`](../charts/) onto the cluster from [`../cluster`](../cluster/), in dependency order.

```bash
make platform      # from the repo root
```

## What it installs

| Order | Release | Namespace | Purpose |
|---|---|---|---|
| 1 | `ingress-classes` | `ingress-system` | The `nginx` IngressClass, owned apart from any controller |
| 2 | `nginx-ingress` | `ingress-nginx` | Ingress controller (DaemonSet + hostPort). Absent in `traefik` mode |
| 1 | `gateway-api-crds` | `ingress-system` | Gateway API CRDs (v1.7.0, standard channel) |
| 3 | `traefik` | `traefik` | Replacement controller and Gateway API implementation. Present in `both` and `traefik` modes |
| 1 | `cert-manager` | `cert-manager` | Certificate management (CRDs included) |
| 2 | `cluster-issuers` | `cert-manager` | Local root CA + `local-ca` ClusterIssuer |
| 3 | `argocd` | `argocd` | GitOps controller, UI at https://argocd.localhost |
| 3 | `kube-prometheus-stack` | `monitoring` | Prometheus, Grafana, Alertmanager (skipped with `LITE=1`) |
| 4 | `demo-app` | `demo` | Ingress vs Gateway API demo; HTTPRoutes only when Traefik is installed |

Releases in the same step install in parallel.

## How it finds things

- **Kubeconfig:** read from `../cluster/terraform.tfstate` (the cluster stage's output), so the repo can live anywhere. Override with `-var kubeconfig_path=...`.
- **Charts:** `../charts/<name>`. Terraform downloads the upstream dependencies itself (`dependency_update = true`); no manual `helm dependency update` is needed.

## Variables

| Name | Default | Description |
|---|---|---|
| `kubeconfig_path` | `null` | Kubeconfig to use; `null` reads it from the cluster state |
| `install_monitoring` | `true` | Install kube-prometheus-stack (`false` in the lite profile) |
| `ingress_mode` | `nginx` | `nginx`, `both` or `traefik`; set with `make ingress MODE=...` ([runbook](../docs/ingress-migration.md)) |
| `migration_ports` | `{http=8080, https=8443}` | Traefik's ports while running side by side |
| `install_demo` | `true` | Install the demo app ([Ingress vs Gateway API](../docs/ingress-vs-gateway-api.md)) |

## Outputs

| Name | Description |
|---|---|
| `argocd_url`, `grafana_url`, `prometheus_url` | UI URLs |
| `argocd_initial_password_cmd` | Prints the Argo CD admin password |
| `ca_certificate_cmd` | Saves the root CA certificate to `local-ca.crt` |
| `ingress_mode`, `traefik_http_port`, `traefik_https_port` | Current migration state (used by the smoke test) |
| `demo_urls` | Demo app URLs, Ingress and Gateway API |

## Teardown

```bash
terraform -chdir=platform destroy    # platform only, the cluster stays
```
