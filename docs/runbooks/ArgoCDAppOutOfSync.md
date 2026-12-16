# ArgoCDAppOutOfSync

**Severity:** warning. **Source:** [`charts/slo`](../../charts/slo/templates/rules.yaml).

An Argo CD app has not matched Git for 15 minutes. Every app in the lab syncs
automatically, so this means syncs are failing, or someone turned automation off.

## What to check

```bash
kubectl -n argocd get application <name> -o jsonpath='{.status.operationState.phase}: {.status.operationState.message}{"\n"}'
kubectl -n argocd get application <name> -o jsonpath='{.status.conditions}{"\n"}'
kubectl -n argocd get application <name> -o jsonpath='{.spec.syncPolicy}{"\n"}'
```

Common causes:

- **Sync fails:** a manifest the API server rejects (validation, an admission policy
  such as the Kyverno rules in `secure-apps`, a missing CRD). The operation message
  names the resource.
- **Cannot render:** a Helm error or an unreachable chart repository; see
  `kubectl -n argocd logs deploy/argocd-repo-server --tail=50`.
- **Drift that keeps coming back:** a controller or webhook edits a field Argo CD
  manages. Add the field to `ignoreDifferences` (see the monitoring app for an example)
  instead of turning self-heal off.
- **Automation turned off** during an incident and not turned back on.
