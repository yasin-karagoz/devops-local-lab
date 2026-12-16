# DevOps Local Lab

> A production-style platform engineering lab that runs entirely on your laptop. No cloud account, no bill.

One command gives you a multi-node Kubernetes cluster with a local image registry, ingress, TLS from a local certificate authority, GitOps with Argo CD, and Prometheus/Grafana monitoring. It is built with the same tools and patterns platform teams use in production, so it works both as a hands-on learning lab and as a sandbox for trying platform changes safely.

```bash
make up      # create the cluster and install the platform (~10 min)
make test    # smoke-test everything end to end
make down    # tear it all down
```

---

## What you get

```
                         your browser
                              │  https://*.localhost  (ports 80/443)
┌─────────────────────────────▼──────────────────────────────────────┐
│ Kind cluster  (1 control-plane + 2 workers, Kubernetes v1.37)      │
│                                                                    │
│  ingress-nginx ──► Argo CD      https://argocd.localhost           │
│        │       ──► Grafana      https://grafana.localhost          │
│        │       ──► Prometheus   https://prometheus.localhost       │
│        │       ──► demo app     https://ingress-demo.localhost     │
│        │                                                           │
│  cert-manager ── local-ca ClusterIssuer ── TLS for every ingress   │
└────────────────────────────────────────────────────────────────────┘
          ▲
          │ image pulls
  localhost:5001  local registry  ◄── docker push from your machine
```

| Layer | Tool | Where |
|---|---|---|
| Cluster | Kind + Terraform (`tehcyx/kind`) | [`cluster/`](cluster/) |
| Image registry | `registry:3` container on the Kind network | [`cluster/registry.tf`](cluster/registry.tf) |
| Platform install | Terraform Helm provider | [`platform/`](platform/) |
| Ingress | ingress-nginx today, with a tested, reversible migration to Traefik | [`charts/nginx-ingress`](charts/nginx-ingress/), [`charts/traefik`](charts/traefik/), [docs/ingress-migration.md](docs/ingress-migration.md) |
| Gateway API | Traefik as the Gateway; the same demo app exposed through Ingress and HTTPRoute | [`charts/gateway-api-crds`](charts/gateway-api-crds/), [`charts/demo-app`](charts/demo-app/), [docs/ingress-vs-gateway-api.md](docs/ingress-vs-gateway-api.md) |
| TLS | cert-manager + a local root CA | [`charts/cert-manager`](charts/cert-manager/), [`charts/cluster-issuers`](charts/cluster-issuers/) |
| GitOps | Argo CD: Terraform creates one root app, Argo CD installs the rest from Git, release channels as files | [`gitops/`](gitops/), [docs/gitops.md](docs/gitops.md) |
| Supply chain | Kyverno: keyless (Sigstore) signature verification, digest pinning, workload rules in CEL | [`charts/policies`](charts/policies/), [docs/supply-chain.md](docs/supply-chain.md) |
| Service mesh | Istio ambient (optional): mTLS, identity policy at L4 and L7, in-mesh HTTPRoute canary and timeouts | [`charts/mesh-demo`](charts/mesh-demo/), [docs/service-mesh.md](docs/service-mesh.md) |
| Monitoring | kube-prometheus-stack | [`charts/kube-prometheus-stack`](charts/kube-prometheus-stack/) |
| SLOs and alerts | Synthetic checks through the ingress, multiwindow burn-rate alerts, Argo CD alerts, a runbook per alert, promtool unit tests | [`charts/slo`](charts/slo/), [docs/observability.md](docs/observability.md), [`docs/runbooks/`](docs/runbooks/) |
| Game day | A bad commit breaks every channel; the page must fire and `git revert` must fix it, in CI on every push | [`scripts/gameday.sh`](scripts/gameday.sh), [docs/game-day.md](docs/game-day.md) |
| Tests | Smoke tests + CI that builds the whole lab on every PR | [`scripts/smoke-test.sh`](scripts/smoke-test.sh), [`.github/workflows/`](.github/workflows/) |

---

## Prerequisites

| Tool | Version | Install (macOS) |
|---|---|---|
| Docker Desktop, Colima or OrbStack | recent | [docs.docker.com](https://docs.docker.com/desktop/) |
| Terraform | 1.9+ (tested with 1.17) | `brew install terraform` |
| kubectl | 1.36+ | `brew install kubectl` |
| Helm | 3.x | `brew install helm` |

Exact tested versions are pinned in [`.tool-versions`](.tool-versions) (works with `mise` or `asdf`). You do not need the `kind` CLI: the Terraform provider includes it.

**Resources:** give Docker at least **8 GB RAM / 4 CPUs** for the full lab. On smaller machines use the lite profile:

```bash
make up LITE=1    # single node, no monitoring stack
```

---

## Quick start

```bash
git clone https://github.com/yasin-karagoz/devops-local-lab.git
cd devops-local-lab

make up
make test
```

Then open the UIs:

| Service | URL | Login |
|---|---|---|
| Argo CD | https://argocd.localhost | `admin` / `make argocd-password` |
| Grafana | https://grafana.localhost | `admin` / `admin` |
| Prometheus | https://prometheus.localhost | — |
| Demo app (Ingress) | https://ingress-demo.localhost | — |
| Demo app (Gateway API) | https://gateway-demo.localhost:8443 after `make ingress MODE=both` | — |
| Release channels | https://lab.channels.localhost, `dev.`, `prod.` | — |

Most browsers resolve `*.localhost` to `127.0.0.1` automatically. If yours does not, add this line to `/etc/hosts`:

```
127.0.0.1 argocd.localhost grafana.localhost prometheus.localhost ingress-demo.localhost gateway-demo.localhost lab.channels.localhost dev.channels.localhost prod.channels.localhost
```

### Remove the browser certificate warning (optional)

Every certificate in the lab is signed by one local root CA. Trust it once:

```bash
make ca
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain local-ca.crt
```

The CA is recreated with the cluster, so repeat this after `make reset`.

### Use the local registry

```bash
docker build -t localhost:5001/my-app:1.0 .
docker push localhost:5001/my-app:1.0
kubectl run my-app --image=localhost:5001/my-app:1.0
```

---

## Commands

| Command | What it does |
|---|---|
| `make up` | Create the cluster and install the platform |
| `make test` | Run the smoke tests (nodes, registry pulls, workloads, certificates, HTTPS, Ingress and Gateway API routing, synthetic checks and alert rules loaded) |
| `make status` | Show nodes, Helm releases and URLs |
| `make down` | Destroy the platform, then the cluster |
| `make reset` | `down` + `up` + `test`: proves the lab rebuilds from scratch |
| `make lint` | Terraform fmt/validate and Helm lint (what CI runs first) |
| `make test-alerts` | Unit-test the alert rules with promtool |
| `make gameday` | Push a bad commit, wait for the SLO page, revert in Git, wait for recovery ([guide](docs/game-day.md)) |
| `make ca` | Export the local root CA certificate |
| `make argocd-password` | Print the initial Argo CD admin password |
| `make ingress MODE=both` | Ingress migration: `nginx` → `both` (side by side) → `traefik`; `both` again rolls back |
| `make ingress-inventory` | List Ingresses and flag nginx annotations Traefik does not support |

---

## Repository layout

```
devops-local-lab/
├── cluster/            Terraform: Kind cluster + local registry
├── platform/           Terraform: bootstrap layer + the Argo CD root app
├── gitops/             What Argo CD syncs: apps (app of apps), release channels
├── charts/             Wrapper Helm charts (upstream chart + local values)
│   ├── ingress-classes/  IngressClass objects, owned apart from any controller
│   ├── nginx-ingress/
│   ├── traefik/          also the Gateway API implementation (GatewayClass + Gateway)
│   ├── gateway-api-crds/ Gateway API v1.7.0 standard CRDs
│   ├── demo-app/         whoami v1/v2 behind both an Ingress and an HTTPRoute
│   ├── argocd-root/      the one Application Terraform creates
│   ├── channel-app/      deployed once per release channel
│   ├── kyverno/          admission controller
│   ├── policies/         signature verification + workload rules
│   ├── istio-base/, istiod/, istio-cni/, ztunnel/   Istio ambient
│   ├── mesh-demo/        mTLS, authorization, in-mesh routing
│   ├── cert-manager/
│   ├── cluster-issuers/  local root CA + `local-ca` ClusterIssuer
│   ├── argocd/
│   ├── kube-prometheus-stack/
│   └── slo/              synthetic checks, burn-rate and Argo CD alerts
├── scripts/            Smoke tests, game day, ingress inventory
├── tests/alerts/       promtool unit tests for the alert rules
├── docs/               Design decisions, runbooks, postmortems, migration and comparison guides
└── Makefile
```

---

## Roadmap

- [x] **Foundation**: reproducible cluster + platform, local CA, smoke tests, CI on every PR
- [x] **Ingress migration**: ingress-nginx → Traefik side by side, cutover and rollback, rehearsed in CI ([runbook](docs/ingress-migration.md))
- [x] **Ingress API vs Gateway API**: the same app exposed both ways, tested in CI, with a written comparison ([guide](docs/ingress-vs-gateway-api.md))
- [x] **GitOps handoff**: Terraform bootstraps, Argo CD owns the rest from Git (app of apps, release channels, promotion by pull request) ([guide](docs/gitops.md))
- [x] **Supply chain**: only images signed by a trusted publisher run, pinned to the verified digest; workload rules enforced at admission ([guide](docs/supply-chain.md))
- [ ] **CI/CD**: reusable workflows that build, scan, sign and promote the lab's own images
- [x] **Service mesh**: Istio ambient mode with mTLS, L4/L7 authorization, in-mesh canary and timeouts, tested in CI ([guide](docs/service-mesh.md))
- [ ] **Mesh observability and cost**: Kiali, mesh metrics, ambient vs sidecar measured ([plan](docs/istio-plan.md))
- [ ] **Operators in Go**: self-service databases and resource right-sizing
- [x] **SLOs and game day**: burn-rate alerts with runbooks and unit tests; a scripted game day in CI (bad commit → page → `git revert`) ([guide](docs/game-day.md))
- [ ] **Dashboards as code**: SLO and error-budget dashboards in Grafana

See [docs/design-decisions.md](docs/design-decisions.md) for why the lab is built the way it is.

---

## Related

- [terraform-infrastructure-examples](https://github.com/yasin-karagoz/terraform-infrastructure-examples): standalone Terraform examples (Docker Desktop Kubernetes, private GKE, local PostgreSQL)
