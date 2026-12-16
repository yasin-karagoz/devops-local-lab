# charts/ — Wrapper Helm charts

Each folder wraps one official upstream chart and holds only the settings the lab changes.

| Chart | Upstream | Version | Purpose |
|---|---|---|---|
| `ingress-classes` | — (local templates) | 1.0.0 | The `nginx` IngressClass, owned apart from any controller |
| `nginx-ingress` | [ingress-nginx](https://kubernetes.github.io/ingress-nginx) | 4.15.1 | HTTP/HTTPS ingress controller (retired upstream) |
| `traefik` | [traefik](https://traefik.github.io/charts) | 43.3.0 (Traefik v3.8.2) | Replacement controller; serves existing nginx-class Ingresses |
| `cert-manager` | [cert-manager](https://charts.jetstack.io) | v1.21.3 | Certificate management |
| `cluster-issuers` | — (local templates) | 1.0.0 | Root CA + `local-ca` ClusterIssuer |
| `argocd` | [argo-cd](https://argoproj.github.io/argo-helm) | 10.20.12 | GitOps controller |
| `kube-prometheus-stack` | [kube-prometheus-stack](https://prometheus-community.github.io/helm-charts) | 96.3.0 | Prometheus, Grafana, Alertmanager |

## How a wrapper chart works

```
charts/cert-manager/
├── Chart.yaml    declares the upstream chart as a pinned dependency
├── Chart.lock    exact resolved version (committed)
└── values.yaml   overrides, nested under the dependency's name
```

```yaml
# Chart.yaml
dependencies:
  - name: cert-manager
    version: "v1.21.3"
    repository: https://charts.jetstack.io
```

```yaml
# values.yaml — keys go under the dependency name
cert-manager:
  crds:
    enabled: true
```

Why this pattern: you maintain only your overrides, upstream fixes arrive by bumping one version, and the chart installs the same way from Terraform, plain Helm or Argo CD.

## What each chart changes

**ingress-classes** (local chart)
- Creates the `nginx` IngressClass (`k8s.io/ingress-nginx`). Kept out of the controller chart so removing ingress-nginx does not delete it; see [docs/ingress-migration.md](../docs/ingress-migration.md)

**nginx-ingress**
- `ingressClassResource.enabled: false`: uses the class from `ingress-classes` instead of creating its own
- `kind: DaemonSet` + `nodeSelector: ingress-ready: "true"` + control-plane toleration: runs on the node whose ports 80/443 are mapped to your machine
- `hostPort` 80/443: binds those ports directly, no LoadBalancer needed
- `admissionWebhooks.enabled: false`: not needed locally, one less moving part

**traefik**
- `kubernetesIngressNGINX` provider: serves `ingressClassName: nginx` Ingresses and translates their annotations
- Native `kubernetesIngress` and CRD providers for Ingresses that later move to `ingressClassName: traefik`
- DaemonSet on the control-plane with `hostPort`; Terraform sets the ports (8080/8443 side by side, 80/443 after cutover)
- Its own `traefik` IngressClass, not the default; access logs on
- `kubernetesGateway` provider: implements the Gateway API. Creates the `traefik` GatewayClass and the `traefik-gateway` Gateway (listeners `web` and `websecure`, both open to routes from any namespace)
- `gateway-tls` Certificate from `local-ca` for the `websecure` listener (template in this chart)

**gateway-api-crds** (local chart)
- The upstream Gateway API v1.7.0 standard-channel CRDs, vendored unchanged, plus upstream's safe-upgrade ValidatingAdmissionPolicy
- Pinned to the version Traefik is built against; see its [README](gateway-api-crds/README.md)

**demo-app** (local chart)
- `traefik/whoami` as `v1` and `v2`, non-root, read-only root filesystem
- Ingress API: `ingress-demo.localhost` plus a canary Ingress (20% to v2, via annotations)
- Gateway API (only when Traefik is installed): HTTPRoutes for `gateway-demo.localhost` with header matching, 80/20 weights, a header filter and an HTTP→HTTPS redirect
- Comparison: [docs/ingress-vs-gateway-api.md](../docs/ingress-vs-gateway-api.md)

**argocd-root** (local chart)
- The one Argo CD Application Terraform creates (`platform`), pointing at [`gitops/apps`](../gitops/apps/) with the cluster facts as values. See [docs/gitops.md](../docs/gitops.md)

**channel-app** (local chart)
- `traefik/whoami` at the version a release channel pins, with an Ingress at `<channel>.channels.localhost`. Deployed once per file in [`gitops/channels`](../gitops/channels/)

**kyverno**
- Kyverno v1.20 with one replica per controller; the cleanup controller is off

**policies** (local chart)
- `verify-image-signatures` (ImageValidatingPolicy, keyless Sigstore), `disallow-latest-tag`, `require-resources`, `require-non-root` (ValidatingPolicy, CEL)
- Enforced in namespaces labelled `lab.devops/policy: enforced`; creates `secure-apps`. See [docs/supply-chain.md](../docs/supply-chain.md)

**istio-base, istiod, istio-cni, ztunnel**
- Istio 1.30.9 with `profile: ambient`, from the official OCI charts. Optional (`install_mesh`). Istio does not install Gateway API CRDs; `gateway-api-crds` owns them

**mesh-demo** (local chart)
- Ambient namespace with a waypoint, STRICT mTLS, L4 and L7 AuthorizationPolicies, and an in-mesh HTTPRoute (header match, 90/10 weights, 2s timeout). See [docs/service-mesh.md](../docs/service-mesh.md)

**cert-manager**
- `crds.enabled: true`: installs the CRDs with the chart
- `replicaCount: 1`

**cluster-issuers** (local chart)
- `selfsigned-bootstrap` ClusterIssuer → `local-ca` root Certificate (ECDSA, 10 years) → `local-ca` ClusterIssuer
- Every ingress uses `cert-manager.io/cluster-issuer: local-ca`

**argocd**
- `server.insecure: true`: TLS ends at the ingress controller
- Ingress at `argocd.localhost` with a `local-ca` certificate
- Single replicas, Dex (SSO) disabled, anonymous access off, default policy read-only

**kube-prometheus-stack**
- Grafana at `grafana.localhost`, Prometheus at `prometheus.localhost`, both with `local-ca` certificates
- `serviceMonitorSelectorNilUsesHelmValues: false` (and the PodMonitor equivalent): Prometheus picks up monitors from every namespace, not only this release's
- `retention: 7d`, single replica
- Grafana `admin/admin`: local only, to be replaced with a sealed secret

## Working with the charts directly

```bash
helm dependency update charts/argocd
helm template argocd charts/argocd -n argocd | less
helm upgrade --install argocd charts/argocd -n argocd --create-namespace
```

## Upgrading an upstream chart

1. Change `version` under `dependencies` in `Chart.yaml`.
2. `helm dependency update charts/<name>` (updates `Chart.lock`).
3. Read the upstream release notes for renamed values; `helm template` and diff the output.
4. `make lint`, then `make reset` (or let CI run the full lab).
5. Commit `Chart.yaml` and `Chart.lock`, not the downloaded `.tgz`.
