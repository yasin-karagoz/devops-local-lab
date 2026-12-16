# ArgoCDAppUnhealthy

**Severity:** warning. **Source:** [`charts/slo`](../../charts/slo/templates/rules.yaml).

An Argo CD app has not been Healthy for 15 minutes: Degraded, Missing, Progressing
(stuck rollout) or Unknown.

## What to check

```bash
kubectl -n argocd get application <name> -o jsonpath='{.status.health}{"\n"}'
kubectl -n argocd get application <name> -o jsonpath='{range .status.resources[?(@.health.status!="Healthy")]}{.kind}/{.name}: {.health.status} {.health.message}{"\n"}{end}'
```

The second command lists the resources that make the app unhealthy. Then look at
those resources directly (`kubectl describe`, events, pod logs).

Common causes in this lab:

- **Progressing for a long time:** a Deployment rollout that cannot finish, often an
  image that cannot be pulled or a pod that never becomes ready.
- **Degraded:** a crash-looping pod, or an HPA that cannot read metrics (Kind has no
  metrics-server; see `charts/istiod/values.yaml` for an example).
- **Missing:** the resource was deleted outside Git; Argo CD recreates it on the next sync
  if self-heal is on.

If a recent commit caused it, revert the commit rather than fixing the cluster by
hand: a manual fix is undone by the next sync.
