# GitOps: Terraform bootstraps, Argo CD owns

The lab is split into two layers with different owners.

```
 Terraform (platform/)                       Argo CD (gitops/)
 ─────────────────────                       ─────────────────
 Kind cluster, local registry                monitoring        charts/kube-prometheus-stack
 IngressClasses, ingress-nginx / Traefik     demo-app          charts/demo-app
 Gateway API CRDs                            release-channels  ApplicationSet → channel-lab / -dev / -prod
 cert-manager + local CA                     kyverno, policies charts/kyverno, charts/policies
 Argo CD
 root Application "platform" ───────────────► gitops/apps  (app of apps)
```

**Terraform owns the bootstrap layer:** whatever must exist before Argo CD can work, or depends on facts only Terraform knows (host ports, which ingress controller is live). **Argo CD owns everything above it:** it syncs from Git, corrects drift (`selfHeal`) and removes what was deleted from Git (`prune`).

Terraform creates exactly one Argo CD object, the root Application `platform` ([`charts/argocd-root`](../charts/argocd-root/)). It points at [`gitops/apps`](../gitops/apps/), a Helm chart whose templates are Argo CD Applications. Terraform passes the cluster facts it owns to that chart as values:

| Value | From | Used for |
|---|---|---|
| `cluster.ingressMode` | `ingress_mode` | The demo app's HTTPRoutes exist only when Traefik runs |
| `cluster.traefikHttpsPort` | migration ports | The HTTP→HTTPS redirect port |
| `apps.monitoring`, `apps.demo`, `apps.channels` | `install_*` variables | Which Applications exist (the lite profile turns monitoring off) |

`make ingress MODE=...` updates those values, and Argo CD re-renders the demo app within seconds.

## Where Argo CD syncs from

| Variable | Default | |
|---|---|---|
| `gitops_repo_url` | this repository on GitHub | Point it at **your fork** to see your own changes deployed |
| `gitops_revision` | `main` | A branch, tag or commit |

Argo CD reads Git, not your working copy. A change under `gitops/` or `charts/` reaches the cluster when it is pushed to the repository and revision above. CI sets both to the commit under test, so every push tests its own GitOps state.

## Release channels

[`gitops/channels/`](../gitops/channels/) has one file per channel:

```yaml
# gitops/channels/prod.yaml
name: prod
version: v1.10.4
```

The `release-channels` ApplicationSet (git files generator) turns each file into an Application `channel-<name>`. Each one deploys [`charts/channel-app`](../charts/channel-app/) at that version into namespace `channel-<name>`, at `https://<name>.channels.localhost`.

| Channel | Version | Role |
|---|---|---|
| lab | v1.12.0 | Gets every new version first |
| dev | v1.11.0 | Promoted from lab after it is healthy there |
| prod | v1.10.4 | Promoted from dev, only in a reviewed pull request |

**Promotion is a pull request** that changes one line:

```diff
 # gitops/channels/prod.yaml
 name: prod
-version: v1.10.4
+version: v1.11.0
```

After merge, Argo CD rolls out the new version to `channel-prod` and nothing else. Review, history and rollback (`git revert`) come from Git. A new channel is a new file; deleting the file deletes the channel (`prune`).

The channels here are namespaces in one cluster. The same ApplicationSet works across clusters by adding a `cluster` field to each file and using it as the destination.

## Day to day

```bash
kubectl -n argocd get applications            # sync and health of everything
make argocd-password                          # then https://argocd.localhost (admin)
kubectl -n argocd get application platform -o jsonpath='{.spec.source.helm.valuesObject}'
```

The smoke test (`make test`) waits for every Application to be Synced and Healthy, then checks that each channel serves the version its file pins.

## What is deliberately not in Git

- **Argo CD itself** is installed and upgraded by Terraform. Letting Argo CD manage its own install is possible, but a bad sync can lock you out of the tool you need to fix it. Keeping it in the bootstrap layer is the safer default for a lab.
- **Ingress controllers and cert-manager** stay in Terraform because the migration runbook switches them with `make ingress` and they own host ports.
- **Secrets.** Nothing in this lab needs one yet. When it does, the plan is Sealed Secrets or External Secrets, never plain Secrets in Git.
