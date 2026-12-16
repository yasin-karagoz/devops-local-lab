# Migrating from ingress-nginx to Traefik

A hands-on, reversible migration from the retired ingress-nginx controller to Traefik, rehearsed end to end in CI on every push.

> **Why this matters:** ingress-nginx is retired upstream (its last release was in March 2026), so it no longer receives security fixes. Almost every Kubernetes platform has to replace it. The hard part is not installing a new controller; it is moving live traffic without breaking the Ingresses, annotations and TLS that teams depend on.

---

## The approach in one picture

```
 Phase 0: nginx                 Phase 1: both                       Phase 2: traefik
 ───────────────               ───────────────────────────          ─────────────────────
  :80/:443 → ingress-nginx       :80/:443   → ingress-nginx           :80/:443 → Traefik
                                 :8080/:8443 → Traefik (same          ingress-nginx removed
                                               Ingress objects)
          make ingress MODE=both        make ingress MODE=traefik
          ◄──────── rollback: make ingress MODE=both ────────
```

The key idea: **the Ingress objects never change.** Traefik's `kubernetesIngressNGINX` provider serves `ingressClassName: nginx` Ingresses as they are and translates their `nginx.ingress.kubernetes.io/*` annotations. Teams do not have to touch anything until the controller swap is done and verified.

---

## The design choices that make it safe

### 1. The IngressClass is not owned by the controller

By default the ingress-nginx chart creates the `nginx` IngressClass. Uninstall the controller and the class is deleted with it, and every Ingress pointing at it stops being served, **including by Traefik**, which only serves classes that exist with the `k8s.io/ingress-nginx` controller value.

So the lab moves the class into its own release ([`charts/ingress-classes`](../charts/ingress-classes/)) and tells ingress-nginx not to create it:

```yaml
# charts/nginx-ingress/values.yaml
ingress-nginx:
  controller:
    ingressClassResource:
      enabled: false
```

Now controllers can come and go while the class and every Ingress stay in place.

### 2. A second lane for the new controller

On Kind, the control-plane node maps host ports 80/443 to the ingress controller. The cluster also maps **8080/8443** ([`cluster/main.tf`](../cluster/main.tf)), so Traefik can run next to ingress-nginx and serve the same hosts on a different port. In a cloud environment the equivalent is a second load balancer and a DNS record you can test against before switching.

### 3. One switch, three states

```bash
make ingress MODE=nginx     # Phase 0: ingress-nginx only
make ingress MODE=both      # Phase 1: side by side
make ingress MODE=traefik   # Phase 2: Traefik only
```

`platform/main.tf` turns the mode into which releases exist and which ports Traefik binds. The two controller releases deliberately do **not** depend on each other: when you cut over, Terraform removes ingress-nginx and moves Traefik to 80/443 in the same apply, so the new Traefik pod starts as soon as the port is free.

The chosen mode is saved in `platform/ingress-mode.auto.tfvars` (git-ignored), so later `make platform` runs keep it.

### 4. Tests at every step

`make test` knows the mode and checks every hostname through every controller that should be serving it, with TLS verified against the lab's CA. In `both` mode that means each host is checked on 443 (ingress-nginx) **and** on 8443 (Traefik).

---

## Runbook

### Step 1: Inventory

```bash
make ingress-inventory
```

Lists every Ingress, its class and its nginx annotations, marked as:

| Mark | Meaning | Action |
|---|---|---|
| *(none)* | Supported | Nothing |
| `[review]` | Supported, but behaves differently (auth, CORS, affinity, retries, rate limits, regex, rewrites, snippets…) | Add a test that exercises it |
| `[UNSUPPORTED]` | Traefik ignores it | Redesign before cutover: a Traefik Middleware, an app change, or drop it |

The script exits with code 2 if anything is unsupported, so it can gate a pipeline.

Also compare your ingress-nginx **ConfigMap** (global settings) with Traefik's provider options. Some defaults differ, for example request buffering (on by default in NGINX, opt-in in Traefik) and the HTTP→HTTPS redirect, which ingress-nginx applies by default for TLS Ingresses.

### Step 2: Run side by side

```bash
make ingress MODE=both
make test
```

Then test the real behaviour of your important routes against the new lane:

```bash
curl -v --resolve argocd.localhost:8443:127.0.0.1 https://argocd.localhost:8443/
```

Compare status codes, redirects, headers, body size limits and timeouts between `:443` and `:8443`. Read Traefik's access log for errors:

```bash
kubectl -n traefik logs daemonset/traefik -f
```

### Step 3: Cut over

```bash
make ingress MODE=traefik
make test
```

In production you would shift traffic gradually instead (weighted DNS, or moving one load balancer target at a time) and watch error rates and latency between steps.

### Step 4: Roll back if needed

```bash
make ingress MODE=both
```

ingress-nginx comes back on 80/443 and Traefik returns to the migration lane. Because nothing changed in the Ingress objects, rollback is a controller change only. CI rehearses this rollback on every push.

### Step 5: Decommission and modernise

Once Traefik has been stable for a while:

1. Remove the migration lane (or keep it for the next migration).
2. Optionally move Ingresses from the compatibility provider to Traefik-native configuration (`ingressClassName: traefik` plus Middlewares), one team at a time.
3. Longer term, consider the Gateway API (see the Ingress vs Gateway API lab), which Traefik also implements.

---

## Known behaviour differences

From Traefik v3.8's documentation of the ingress-nginx provider (summarised; check the [current docs](https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/ingress-nginx/) for your version):

| Area | Difference |
|---|---|
| Authentication | Forward auth forwards the original request instead of an NGINX sub-request; no auth caching |
| Load balancing | Round robin only (no EWMA or IP hash) |
| Session affinity | Persistent mode only |
| Retries | A retry may go to the same backend |
| Rate limiting | Token bucket instead of NGINX's leaky bucket: slightly more lenient under bursts |
| Paths | Traefik keeps trailing slashes; NGINX removes them by default |
| CORS | Headers handled differently for pre-flight vs normal requests |
| Backend protocols | `AUTO_HTTP` and `FCGI` not supported |
| Global settings | Some ConfigMap-level NGINX behaviours have no per-Ingress override in Traefik |

---

## How this maps to a production migration

| Lab | Production |
|---|---|
| Migration lane on host ports 8080/8443 | A second load balancer with its own IP and a test DNS name |
| `make ingress MODE=both` | Deploy the new controller alongside; route a test domain or a small weight to it |
| `make test` on both lanes | Synthetic checks and SLO dashboards per controller |
| `make ingress MODE=traefik` | Shift DNS weights or load balancer targets in steps, watching error rate and latency |
| `make ingress MODE=both` (rollback) | Shift the weights back; the old controller is still running |
| IngressClass in its own release | Same: never let a controller chart own a class you intend to keep |
