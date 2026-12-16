# Design decisions

Short records of the main choices in the lab: what was decided, what else was considered, and the trade-offs.

---

## 1. Kind for the cluster

**Decision:** Run Kubernetes with [Kind](https://kind.sigs.k8s.io/) (Kubernetes in Docker), managed by Terraform.

**Alternatives:** Docker Desktop's built-in Kubernetes, minikube, k3d/k3s.

**Why:** Kind runs upstream Kubernetes with real multi-node topology, starts in about a minute and is what Kubernetes itself uses for CI. Docker Desktop's cluster is single-node and not scriptable; k3s is lighter but is a different distribution.

**Trade-off:** No real LoadBalancer. The control-plane node maps ports 80/443 to the host and the ingress controller binds them with `hostPort`.

---

## 2. Node image pinned by digest

**Decision:** `cluster/variables.tf` pins `kindest/node` by tag **and** digest, matching the Kind release the Terraform provider bundles (provider 0.13 → kind 0.33 → Kubernetes v1.37).

**Why:** Kind node images are built for a specific Kind release. Pinning by digest is what Kind recommends and stops a re-pushed tag from changing the cluster under you.

**Upgrading:** bump the provider, read its kind version, and take the matching image from that Kind release's notes.

---

## 3. Local registry wired with `hosts.toml`

**Decision:** A `registry:3` container joins the `kind` Docker network, and each node gets `/etc/containerd/certs.d/localhost:5001/hosts.toml` pointing at it.

**Why:** Current node images run containerd 2.x, where per-registry `hosts.toml` files are the supported way to configure mirrors. The older inline `registry.mirrors` config in `containerdConfigPatches` no longer applies.

**Test:** the smoke test pushes an image from the host and starts a pod from it, which proves the whole path.

---

## 4. Wrapper Helm charts

**Decision:** Each platform component is a tiny chart (`Chart.yaml` + `values.yaml`) that depends on the official upstream chart.

**Alternatives:** Install upstream charts directly with values files; vendor (copy) upstream charts.

**Why:** Overrides live next to a pinned upstream version, upstream fixes arrive by bumping one line, and the same chart can be installed by Terraform today and by Argo CD later. `Chart.lock` is committed; downloaded `.tgz` archives are not, and Terraform runs the dependency update itself (`dependency_update = true`).

---

## 5. Charts referenced by path inside the repo

**Decision:** `platform/` installs charts from `../charts`, and reads the kubeconfig path from the cluster stage's Terraform state.

**Previously:** charts lived in a separate repo and were found at a hard-coded `~/personal/helm-charts` path, so the lab only worked with one folder layout.

**Next step:** publish the charts as OCI artifacts (local registry and GHCR) so Argo CD can consume versioned charts.

---

## 6. A local certificate authority instead of plain self-signed certificates

**Decision:** cert-manager creates a self-signed **root CA**, and a `local-ca` ClusterIssuer signs every ingress certificate with it ([`charts/cluster-issuers`](../charts/cluster-issuers/)).

**Alternatives:** A `selfSigned` issuer per certificate (every site is a separate untrusted cert); mkcert on the host.

**Why:** One CA to trust (`make ca`) removes browser warnings for every `*.localhost` service, and the smoke test can verify HTTPS properly with `--cacert`. It also mirrors how internal PKI works in companies. The issuers are a Helm release, so `terraform destroy` removes them; the previous `null_resource` + `kubectl apply` left them behind and hid drift.

---

## 7. Terraform installs the platform (superseded by 12)

**Decision:** Terraform installs every chart in dependency order.

**Known limitation:** once Argo CD manages the same releases, two tools would own one thing and fight over it. The GitOps milestone moves to "Terraform bootstraps the cluster and Argo CD; Argo CD owns everything else".

---

## 8. Provider and tool versions are locked

**Decision:** `.terraform.lock.hcl` is committed (with checksums for macOS and Linux, Intel and ARM), chart versions are pinned in `Chart.lock`, and tested CLI versions are in `.tool-versions`.

**Why:** A lab is only useful if it builds the same way for everyone, months later.

---

## 9. Migrating off ingress-nginx to Traefik, side by side

**Decision:** Keep ingress-nginx as the starting point and migrate to Traefik with a reversible, three-state switch (`nginx` → `both` → `traefik`). Full runbook: [ingress-migration.md](ingress-migration.md).

**Alternatives:** Envoy Gateway or NGINX Gateway Fabric (Gateway API only, so every Ingress must be rewritten first); Istio's gateway (only worth it with a mesh); a "big bang" swap.

**Why Traefik:** its `kubernetesIngressNGINX` provider serves existing `nginx`-class Ingresses and understands most ingress-nginx annotations, so the controller can be replaced **before** any team changes its manifests. It also implements the Gateway API, which keeps the next step open.

**What makes it safe:** the IngressClass is owned by its own release, a second port lane lets both controllers serve the same hosts, the smoke test checks every host through every active controller, and CI rehearses cutover **and rollback** on every push.

**Trade-off:** compatibility is not 100%. Some annotations are unsupported or behave differently; `make ingress-inventory` finds them before cutover.

---

## 10. Lite profile

**Decision:** `make up LITE=1` creates a single node and skips the monitoring stack.

**Why:** The full lab needs about 8 GB of RAM for Docker; the lite profile keeps it usable on smaller laptops.

---

## 11. Gateway API next to Ingress, with Traefik as the implementation

**Decision:** Add the Gateway API with Traefik as its implementation, and expose one demo app through both an Ingress and an HTTPRoute. Comparison and guide: [ingress-vs-gateway-api.md](ingress-vs-gateway-api.md).

**Alternatives:** Envoy Gateway or NGINX Gateway Fabric (a second data plane just for Gateway API); Istio's Gateway API support (deferred to the service-mesh milestone, where it will reuse the same HTTPRoutes).

**Why:** Traefik is already the migration target, so one controller serves both APIs and the comparison runs on one data plane. The CRDs are vendored at v1.7.0, the version Traefik v3.8 is built against, and owned by their own release, so upgrading Traefik cannot remove them.

**Trade-off:** the Gateway exists only in `both` and `traefik` modes. In `both` mode it is on the migration ports (8080/8443), so the demo URL carries a port until cutover.

---

## 12. Terraform bootstraps, Argo CD owns

**Decision:** Terraform installs only what Argo CD needs to run and what depends on cluster facts (ingress controllers and host ports, cert-manager, the local CA, Argo CD). It creates one root Application; Argo CD installs everything else from Git. Guide: [gitops.md](gitops.md).

**Alternatives:** Terraform for everything (decision 7: no drift correction, no Git history of what runs); Argo CD for everything, including itself and the ingress controllers (a bad sync can break access to Argo CD, and the ingress cutover needs host-port changes Terraform owns); Flux (equally valid; Argo CD's UI and ApplicationSets make the channels easier to show).

**Why:** this matches how platform teams usually split ownership: infrastructure code builds the cluster and installs the GitOps controller, and Git is the source of truth for the workloads on top. Terraform passes cluster facts down as values on the root app, so the two layers stay in step without Terraform managing app releases.

**Trade-off:** Argo CD reads from GitHub, not your working copy, so local changes under `gitops/` take effect only after a push (or with `gitops_repo_url` pointing at a fork). CI points it at the exact commit under test.

---

## 13. Kyverno with keyless signatures for admission

**Decision:** Kyverno enforces image signatures (Sigstore keyless) and workload rules in namespaces that opt in, using the CEL-based `policies.kyverno.io/v1` types.

**Alternatives:** native `ValidatingAdmissionPolicy` (fine for the workload rules, but it cannot verify signatures); Sigstore policy-controller (signatures only); OPA Gatekeeper (Rego, and signatures need an external provider); key-based cosign signing (a private key to store and rotate).

**Why:** one tool covers both signatures and configuration rules, the rules are CEL like the Kubernetes API itself, and keyless signing ties trust to the publisher's identity instead of a key. Digest pinning means the image that runs is the image that was verified.

**Trade-off:** verification needs network access to Sigstore's public services; the policy webhook adds latency to the first admission of each image (results are cached).

---

## 14. Istio in ambient mode, optional

**Decision:** Istio 1.30 in ambient mode, installed by Argo CD when `install_mesh=true`. Traefik stays the edge; the mesh handles traffic between workloads.

**Alternatives:** sidecar mode (an Envoy per pod; planned as a comparison namespace); Linkerd; Cilium service mesh (would replace the Kind CNI).

**Why:** ambient gives mTLS and identity to every pod in a namespace with a label and no restarts, and adds an L7 proxy (waypoint) only where it is needed. Routing uses the same Gateway API `HTTPRoute` as the edge.

**Trade-off:** it is the heaviest part of the lab, so it is off by default and has its own CI job.
