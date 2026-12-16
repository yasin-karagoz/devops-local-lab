# gateway-api-crds

The [Kubernetes Gateway API](https://gateway-api.sigs.k8s.io/) CRDs, **standard channel v1.7.0**, copied unmodified from the official release (`config/crd/standard/`).

Why vendored instead of downloaded at install time:

- The lab installs offline and identically every time.
- The version is pinned to what the Gateway implementation (Traefik v3.8, built against Gateway API v1.7.0) expects. The `traefik-crds` chart ships an older bundle (v1.5.1).

| Folder | Contents |
|---|---|
| `crds/` | GatewayClass, Gateway, HTTPRoute, GRPCRoute, ReferenceGrant, BackendTLSPolicy, ListenerSet, TLSRoute, TCPRoute, UDPRoute |
| `templates/` | Upstream `safe-upgrades` ValidatingAdmissionPolicy: rejects installing older or experimental-channel CRDs over these |

Helm installs `crds/` only on first install and never upgrades or deletes them. To upgrade, apply the new release's CRDs with `kubectl apply --server-side -f`, then update the files here.
