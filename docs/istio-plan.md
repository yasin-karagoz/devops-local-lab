# Service mesh milestone: Istio (plan)

Status: **phases 1–6 built** (install, demo, mTLS, authorization, traffic, resilience): see [service-mesh.md](service-mesh.md). Phases 7–9 are still planned. This document is the design. It records the decisions, the build order and how each step will be tested, in the same way as the earlier milestones ([ingress migration](ingress-migration.md), [Ingress vs Gateway API](ingress-vs-gateway-api.md)).

## Goals

By the end of the milestone the lab should show, and test in CI:

1. **Zero-trust networking:** mutual TLS between workloads, with plaintext refused (`PeerAuthentication` `STRICT`).
2. **Authorization:** identity-based `AuthorizationPolicy` (default deny, then allow by service account), at L4 and L7.
3. **Traffic management:** canary and header routing *inside* the mesh with the same `HTTPRoute` API the lab already uses at the edge.
4. **Resilience:** timeouts, retries and fault injection, with a test that proves each one.
5. **Observability:** mesh metrics in the existing Prometheus/Grafana, and a service graph (Kiali).
6. **Cost awareness:** measured CPU and memory of the mesh in this lab, written down, comparing ambient mode with sidecars.

Non-goals: multi-cluster mesh, a mesh-wide external CA (cert-manager `istio-csr`), and egress gateways. They are listed under [Later](#later).

## Version

- Istio **1.30.9** (latest patch at the time of writing). Charts come from the OCI registry `oci://ghcr.io/istio/release/charts/{base,istiod,cni,ztunnel,gateway}` (Istio retired `gcr.io/istio-release` and its Google Cloud Storage bucket on 2026-12-16), and images from `docker.io/istio`.
- Before building: check that 1.30 supports Kubernetes 1.37 (the lab's node image). If not, use the newest Istio minor that does, or pin the Kind node image for this milestone.
- The Gateway API CRDs are already installed by the lab ([`charts/gateway-api-crds`](../charts/gateway-api-crds/), v1.7.0). Istio must **not** install its own copy. Check that the Istio version supports v1.7.0.

## Decision: ambient mode first, sidecars as a comparison

| | Ambient (ztunnel + waypoint) | Sidecar (Envoy per pod) |
|---|---|---|
| How a workload joins | Label the namespace `istio.io/dataplane-mode=ambient`; no pod restart | Label `istio-injection=enabled`; every pod restarts with an extra container |
| L4 (mTLS, L4 policy) | ztunnel DaemonSet, one per node | Every sidecar |
| L7 (HTTP routing, retries, L7 policy) | Optional waypoint proxy per namespace or service | Every sidecar |
| Resource cost | Per node plus per waypoint | Per pod |
| Maturity | GA since Istio 1.24 | GA for years; most existing guides use it |
| Fit for a laptop lab | Good: low fixed cost | Heavier as the app count grows |

**Plan:** install ambient as the default (decision D12 in the tracker). Add one namespace that uses sidecars, so the lab can show both data planes and measure the difference on the same app.

**Why not Linkerd or Cilium:** Istio is the most widely deployed mesh, and its ambient mode and Gateway API support fit the lab's direction. Cilium would also replace the Kind CNI, which is a bigger change than this milestone needs. Linkerd's stable releases now come from a vendor. The comparison is worth one paragraph in the final doc, not a second build.

## Architecture

```
                 edge (unchanged)                          mesh (new)
browser ──► Traefik Gateway (traefik ns) ──► HTTPRoute ──► Service ─► ztunnel (node) ─► pod
                                                                │
                                                     waypoint (per namespace, L7)
istio-system:  istiod (control plane)   istio-cni (node agent)   ztunnel (DaemonSet)
monitoring:    Prometheus scrapes istiod, ztunnel, waypoints    Kiali reads Prometheus
```

- **Edge stays on Traefik.** Istio's own ingress gateway is not needed; Traefik keeps serving north-south traffic. Traffic from Traefik into a mesh namespace is plaintext on the Traefik side and is captured by ztunnel on the destination node. The policy step tests what that means for `STRICT` mTLS. If it breaks, the fallback is to enrol the `traefik` namespace in ambient too.
- **East-west routing** uses `HTTPRoute` with a `Service` as `parentRef` (GAMMA). This is the same API as the edge, so the Ingress vs Gateway API comparison carries over.

## Build order

Each phase is a separate commit (or branch) with its own smoke-test checks, in the same style as the current `scripts/smoke-test.sh`.

| Phase | What | Proved by (smoke test) |
|---|---|---|
| 1. Install | Wrapper charts `istio-base`, `istiod` (profile `ambient`), `istio-cni`, `ztunnel`; Terraform variable `install_mesh` (default `false` at first, so the lite profile and CI stay fast); `make mesh` | istiod Ready, ztunnel on every node, `istioctl`-free checks with kubectl |
| 2. Demo services | A small two-tier app in namespace `mesh-demo` (frontend → backend, both whoami-style) in ambient mode | Requests flow; ztunnel logs show the connection; workload certificates issued |
| 3. mTLS | `PeerAuthentication` `STRICT` for the namespace | A pod **outside** the mesh is refused; a pod inside succeeds |
| 4. Authorization | Default-deny `AuthorizationPolicy`, then allow frontend's service account only; one L7 rule (method/path) through a waypoint | Allowed call returns 200, other service account gets 403 or connection reset, L7 rule blocks `DELETE` |
| 5. Traffic | Waypoint + `HTTPRoute` (GAMMA) with 90/10 weights and a header match | Same split check as the demo app (`check_split`) |
| 6. Resilience | Timeouts, retries, fault injection (delay and abort) | Injected delay hits the timeout; injected 503 is retried; counts match |
| 7. Observability | `ServiceMonitor`/`PodMonitor` for istiod, ztunnel and waypoints; Istio Grafana dashboards as JSON in the repo; Kiali at `https://kiali.localhost` via Traefik | Prometheus has `istio_requests_total` for the demo; Kiali responds |
| 8. Sidecar comparison | Namespace `mesh-sidecar` with injection, same app | Same mTLS and authorization checks pass |
| 9. Measure and write up | `kubectl top` and Prometheus queries for ambient vs sidecar at idle and under a fixed `hey`/`fortio` load | Numbers recorded in `docs/service-mesh.md`, **measured in the lab, not estimated** |

## CI

- A new job `mesh` (like `ingress-migration`): `make up` with `TF_VAR_install_monitoring=false` where possible, `make mesh`, smoke test, diagnostics, `make down`.
- Kind on a GitHub-hosted runner has 4 vCPUs and 16 GB RAM, which should fit the lite platform plus ambient mode. The Kiali and monitoring checks may need their own job if the runner is tight.
- Runs on `feature/**` pushes and on PRs, like the other jobs.

## Risks and checks

| Risk | Mitigation |
|---|---|
| Istio CNI on Kind (kindnet) | Ambient supports kindnet; verify in phase 1 before anything else |
| Istio installs or upgrades Gateway API CRDs | Use the lab's CRD chart; do not enable CRD install in Istio's charts |
| Traefik → mesh traffic under `STRICT` mTLS | Test it in phase 3; fallback: enrol `traefik` in ambient |
| Resource use on laptops | Mesh off by default; ambient only; document the measured cost |
| Two controllers act on `HTTPRoute` | Routes use `parentRefs` (Traefik's Gateway vs a Service), so each controller only acts on its own; status shows which one accepted it |

## Deliverables

- Charts: `charts/istio-base`, `charts/istiod`, `charts/istio-cni`, `charts/ztunnel`, `charts/kiali` (wrappers, locked).
- `platform/` releases behind `install_mesh`; `make mesh`.
- `charts/mesh-demo` with policies, routes and fault injection.
- Smoke tests per phase, the `mesh` CI job.
- `docs/service-mesh.md`: the walkthrough, ambient vs sidecar with measured numbers, and a design decision in [design-decisions.md](design-decisions.md).

## Later

- cert-manager `istio-csr`, so mesh certificates chain to the lab's `local-ca`.
- Egress gateway with an allow-list of external hosts.
- Multi-cluster: two Kind clusters, one mesh.
- Argo Rollouts driving the mesh canary weights (fits the GitOps milestone).
