# Ingress API vs Gateway API

The lab exposes one demo app, [`traefik/whoami`](../charts/demo-app/) in two versions (`v1`, `v2`), **both ways**:

| | Ingress API | Gateway API |
|---|---|---|
| URL | https://ingress-demo.localhost | https://gateway-demo.localhost (`:8443` in `both` mode) |
| Objects | `Ingress` + a second "canary" `Ingress` | `GatewayClass`, `Gateway` (platform) + `HTTPRoute` (app) |
| Served by | ingress-nginx, or Traefik's ingress-nginx provider | Traefik's Gateway API provider |
| Available in | every `ingress_mode` | `both` and `traefik` modes |

Both routes do the same job: send about 80% of traffic to `v1` and 20% to `v2`, with TLS from the lab's local CA. The smoke test checks each feature through each API (see [Try it](#try-it)).

---

## The same behaviour, written twice

### Weighted (canary) routing

**Ingress:** a second Ingress for the same host, marked as a canary with controller-specific annotations. Another controller may ignore these annotations or read them differently.

```yaml
# charts/demo-app/templates/ingress.yaml (canary part)
metadata:
  annotations:
    nginx.ingress.kubernetes.io/canary: "true"
    nginx.ingress.kubernetes.io/canary-weight: "20"
```

**Gateway API:** weights are a standard field on the backend reference.

```yaml
backendRefs:
  - name: whoami-v1
    port: 80
    weight: 80
  - name: whoami-v2
    port: 80
    weight: 20
```

### Header-based routing

**Ingress:** there is no field for it. ingress-nginx does it with more canary annotations (`canary-by-header`); other controllers use their own CRDs or annotations.

**Gateway API:** a standard match.

```yaml
- matches:
    - headers:
        - name: X-Version
          value: v2
  backendRefs:
    - name: whoami-v2
      port: 80
```

### Adding a request header

**Ingress:** controller-specific (`configuration-snippet` on ingress-nginx is risky enough that recent versions disable it by default; Traefik uses a `Middleware` CRD).

**Gateway API:** the standard `RequestHeaderModifier` filter.

### HTTP → HTTPS redirect

**Ingress:** `ssl-redirect` annotation (ingress-nginx), an entry-point setting or `Middleware` (Traefik).

**Gateway API:** an HTTPRoute on the HTTP listener with the standard `RequestRedirect` filter.

### TLS

**Ingress:** each Ingress lists its own `tls:` block and secret; cert-manager reads the `cert-manager.io/cluster-issuer` annotation.

**Gateway API:** TLS is set once on the Gateway listener (`certificateRefs`). App teams attach routes to the listener and never handle certificates. In this lab the platform-owned `gateway-tls` certificate lives in the `traefik` namespace.

---

## Who owns what

This is the biggest difference, more than any single feature.

```
Ingress API                          Gateway API

 IngressClass   (cluster admin)       GatewayClass  (infrastructure provider)
      │                                    │
 Ingress        (app team)            Gateway       (platform team: listeners, ports, TLS,
   host, paths, TLS, and                   │                       which namespaces may attach)
   every controller annotation        HTTPRoute     (app team: hosts, matches, filters, weights)
```

With Ingress, one object holds everything, so an app team can change TLS or controller behaviour through annotations. Platform teams usually stop that with admission policies.

With Gateway API, the split is in the API itself:
- The platform team owns the `Gateway`: it decides ports, certificates, and which namespaces may attach routes (`allowedRoutes`; this lab allows all).
- App teams own `HTTPRoute`s in their own namespaces.
- Routing to a Service in another namespace needs a `ReferenceGrant` from that namespace.

---

## Feature comparison

| Need | Ingress API | Gateway API (standard channel) |
|---|---|---|
| Host and path routing | Yes | Yes |
| Header, query and method matching | Annotations / vendor CRDs | Yes |
| Weighted traffic split | Annotations / vendor CRDs | Yes |
| Header changes, redirects, URL rewrites | Annotations / vendor CRDs | Yes (filters) |
| Request mirroring | Vendor-specific | Yes (filter) |
| Timeouts | Annotations | Yes (`timeouts`) |
| TLS termination | Per Ingress | Per listener, owned by the platform |
| gRPC, TLS passthrough, TCP, UDP | Not in the API | `GRPCRoute`, `TLSRoute`, `TCPRoute`, `UDPRoute` (all `v1` in the v1.7.0 standard channel; support varies by implementation) |
| Cross-namespace references | No | Yes, with `ReferenceGrant` |
| Status on the route | Load balancer address only | Per-parent conditions (`Accepted`, `ResolvedRefs`) |
| Portable across controllers | Only the basic fields | Core features are covered by conformance tests |
| Maturity | Stable, frozen (no new features) | GA since v1.0 (2023); this lab uses v1.7.0 |

Notes:
- "Annotations / vendor CRDs" means the feature exists, but every controller does it differently, so moving between controllers means rewriting.
- Implementations declare which Gateway API features they support; extended features are optional. Check your implementation's conformance report.

---

## When to use which

**Stay on Ingress (for now) when:**
- Your routing is simple host/path with TLS, and it works.
- You depend on controller features that have no Gateway API equivalent yet.
- You are mid-migration between controllers. Change one thing at a time: in this lab the controller moves first ([ingress-migration.md](ingress-migration.md)) and the API second.

**Choose Gateway API when:**
- You need canaries, header routing or redirects without vendor annotations.
- Several teams share the entry point and you want the platform/app ownership split.
- You want to keep the option of changing implementation (Traefik, Envoy Gateway, Istio, Cilium, cloud load balancers) without rewriting routes.
- You plan a service mesh: Istio uses the same API for ingress and in-mesh traffic.

**Moving from Ingress to Gateway API:**
1. Install the Gateway API CRDs and an implementation next to the current controller (here: Traefik in `both` mode).
2. Create one platform-owned `Gateway` with the TLS listeners.
3. Convert Ingresses to HTTPRoutes one app at a time. [`ingress2gateway`](https://github.com/kubernetes-sigs/ingress2gateway) gives a first draft; review annotations by hand. `make ingress-inventory` lists the annotations in use.
4. Test on a new host or port, move DNS (here: the host port), then delete the Ingress.

---

## How the lab is wired

| Piece | Where | Notes |
|---|---|---|
| Gateway API CRDs v1.7.0 (standard channel) | [`charts/gateway-api-crds`](../charts/gateway-api-crds/) | Vendored. Traefik v3.8 is built against v1.7.0; the `traefik-crds` chart ships an older version |
| `GatewayClass traefik`, `Gateway traefik-gateway` | [`charts/traefik/values.yaml`](../charts/traefik/values.yaml) | Listeners `web` (container port 8000) and `websecure` (8443), mapped to the same host ports as Traefik's entry points |
| `gateway-tls` certificate | [`charts/traefik/templates/gateway-certificate.yaml`](../charts/traefik/templates/gateway-certificate.yaml) | Issued by `local-ca` |
| Demo app, Ingresses, HTTPRoutes | [`charts/demo-app`](../charts/demo-app/) | HTTPRoutes are rendered only when Traefik is installed |

Turn the demo off with `-var install_demo=false` (or `TF_VAR_install_demo=false`).

---

## Try it

```bash
make up && make ingress MODE=both      # Traefik next to ingress-nginx; Gateway on :8080/:8443

# Ingress: ~80/20 between v1 and v2 (look at "Name:")
for i in $(seq 20); do curl -sk https://ingress-demo.localhost/ | grep Name; done | sort | uniq -c

# Gateway API: same split
for i in $(seq 20); do curl -sk https://gateway-demo.localhost:8443/ | grep Name; done | sort | uniq -c

# Gateway API: header match pins you to v2
curl -sk -H 'X-Version: v2' https://gateway-demo.localhost:8443/ | grep Name

# Gateway API: header added by a filter, redirect from HTTP
curl -sk https://gateway-demo.localhost:8443/ | grep X-Routed-By
curl -si http://gateway-demo.localhost:8080/ | head -3

# Route status: Accepted / ResolvedRefs
kubectl -n demo describe httproute whoami      # Status → Parents → Conditions

make test                              # checks all of the above
```

After `make ingress MODE=traefik` the Gateway moves to ports 80/443: https://gateway-demo.localhost.
