# ChannelProbesMissing

**Severity:** warning. **Source:** [`charts/slo`](../../charts/slo/templates/rules.yaml).

Prometheus has no `probe_success` results for job `channel-availability`. The
availability SLO is not being measured, so its alerts **cannot fire**. Treat this
as urgent if a change is about to roll out.

## What to check

```bash
kubectl -n monitoring get deploy blackbox-exporter
kubectl -n monitoring logs deploy/blackbox-exporter --tail=50
kubectl -n monitoring get probes
kubectl -n argocd get application slo
```

- **Exporter down or crash-looping:** usually a broken module in the generated
  config (`kubectl -n monitoring get secret blackbox-config -o jsonpath='{.data.blackbox\.yaml}' | base64 -d`).
- **Probe objects missing:** the `slo` Argo CD app is out of sync or was deleted.
- **Prometheus not picking up Probes:** `probeSelectorNilUsesHelmValues: false` must be
  set in [`charts/kube-prometheus-stack/values.yaml`](../../charts/kube-prometheus-stack/values.yaml).
  Check Status → Targets in Prometheus for `probe/monitoring/channel-*`.
