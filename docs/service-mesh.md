# Service mesh: Istio ambient mode

Istio 1.30 in **ambient mode**: no sidecars. Turn it on with:

```bash
make up TF_VAR_install_mesh=true          # or: export TF_VAR_install_mesh=true; make platform
make test
```

It needs about 1.5 GB more memory, so it is off by default. Argo CD installs it from Git like the other apps ([GitOps](gitops.md)). The design and the phases still to build are in [istio-plan.md](istio-plan.md).

## What runs

```
istio-system:  istiod (control plane) · istio-cni (node agent) · ztunnel (DaemonSet, L4 + mTLS)

mesh-demo   (istio.io/dataplane-mode=ambient, istio.io/use-waypoint=waypoint)
  client ──► backend (Service) ──► waypoint (Envoy, L7) ──► backend-v1 / backend-v2
  intruder ─┘                         policy, routing, timeouts
mesh-outside (not in the mesh)
  outsider ──► backend.mesh-demo  ✗ refused (plaintext)
```

- **ztunnel**, one per node, gives every pod in an ambient namespace a workload identity (SPIFFE, from its service account) and mutual TLS, with no change to the pods.
- **The waypoint** is an Envoy proxy for one namespace. Only traffic that needs L7 features goes through it: HTTP routing, method-level policy, timeouts. It is a Gateway API `Gateway` with class `istio-waypoint`, created from Git like any other object.
- **istiod** runs as one replica with its HorizontalPodAutoscaler turned off. Kind has no metrics-server, so the HPA could never read CPU, and Argo CD would report istiod as Degraded.

| Object | Enforced by | Effect |
|---|---|---|
| `PeerAuthentication strict` | ztunnel | Only mutual TLS; plaintext from outside the mesh is refused |
| `AuthorizationPolicy backend-via-waypoint` (selector) | ztunnel (L4) | Backend pods accept connections only from the waypoint's identity, so nothing reaches a pod while bypassing L7 policy |
| `AuthorizationPolicy backend-client-get-only` (targetRefs: Services) | waypoint (L7) | Only the `client` service account, only `GET` |
| `HTTPRoute backend` (parent: the Service) | waypoint | `x-version: v2` → v2; otherwise 90/10 between v1 and v2; 2s request timeout |

The `HTTPRoute` is the same API the lab uses at the edge ([Ingress vs Gateway API](ingress-vs-gateway-api.md)); here its parent is a Service instead of a Gateway (the GAMMA pattern). The same route object works for edge and in-mesh traffic.

## What `make test` proves

| Check | Expected |
|---|---|
| client → backend | 200, through ztunnel and the waypoint |
| client `POST` | 403 from the waypoint (L7 policy) |
| intruder (another service account) → backend | 403 |
| intruder → backend-v1 directly | 403 (the L7 policy covers every backend Service) |
| outsider, not in the mesh → backend | connection refused (STRICT mTLS) |
| request that takes 3s | 504 after the 2s route timeout |
| `x-version: v2` | 10 of 10 to v2 |
| no header | mostly v1, some v2, over 60 requests |

## Try it

On Linux, raise the inotify limits first. Kind runs every node on the same
host, and ztunnel and istio-cni watch certificate files; with the common
default of 128 inotify instances, ztunnel crash-loops with "Too many open
files". CI does the same before `make up`.

```bash
sudo sysctl -w fs.inotify.max_user_instances=1024 fs.inotify.max_user_watches=524288
make up TF_VAR_install_mesh=true
```

```bash
kubectl -n mesh-demo exec deploy/client -- curl -s http://backend/ | grep Name
kubectl -n mesh-demo exec deploy/client -- curl -s -X POST http://backend/        # RBAC: access denied
kubectl -n mesh-demo exec deploy/intruder -- curl -s http://backend/              # RBAC: access denied
kubectl -n mesh-outside exec deploy/outsider -- curl -sv --max-time 3 http://backend.mesh-demo/   # connection reset
kubectl -n mesh-demo exec deploy/client -- curl -s -o /dev/null -w '%{http_code}\n' 'http://backend/?wait=3s'   # 504
```

## Why ambient

| | Ambient | Sidecar |
|---|---|---|
| Joining the mesh | Label the namespace; no restart | Label, then restart every pod with an extra container |
| Cost | ztunnel per node, a waypoint only where L7 is needed | An Envoy in every pod |
| L4 security (mTLS, identity policy) | Always on, in ztunnel | In each sidecar |
| L7 features | In the waypoint, per namespace or service | In each sidecar |

Ambient has been GA since Istio 1.24. For a lab, and for many clusters, it gives mTLS everywhere at a fraction of the sidecar cost and adds L7 only where it is needed. The sidecar comparison namespace and the measured numbers are phases 8 and 9 of the [plan](istio-plan.md).

## Not yet

- Mesh metrics in Prometheus and Kiali (plan phase 7).
- Sidecar namespace and measured resource cost (phases 8–9).
- Traffic from Traefik into the mesh: the edge still talks plaintext to the mesh namespaces' Services. The demo namespace is reached only from inside the cluster.
