# ChannelAvailabilityFastBurn

**Severity:** critical (page). **Source:** [`charts/slo`](../../charts/slo/templates/rules.yaml).

More than 14.4% of the synthetic checks for a release channel failed over both
the last 5 minutes and the last hour. Users of `https://<channel>.channels.localhost`
are getting errors now, and at this rate the channel's 30-day error budget is
gone in about two days.

## 1. Confirm what users see

```bash
curl -sk --resolve lab.channels.localhost:443:127.0.0.1 -o /dev/null -w '%{http_code}\n' https://lab.channels.localhost/
```

In Prometheus: `probe_success{job="channel-availability"}` (which channels fail)
and `probe_http_status_code{job="channel-availability"}` (how they fail).

| Status | Usually means |
|---|---|
| 503 | The Ingress has no usable backend: Service missing, or no endpoints (pods not ready, or a Service `targetPort` that no container port matches) |
| 404 | No Ingress rule for the host (Ingress deleted or wrong host/class) |
| 200, check still failing | Body does not name the channel: traffic is reaching the wrong app |
| 0 (no status) | Ingress controller down, or TLS failing |

## 2. Did something just change?

Most outages follow a change. Check Git and Argo CD first:

```bash
kubectl -n argocd get applications -l lab.devops/channel     # revision each channel runs
git log --oneline -5 -- charts/channel-app gitops/channels   # recent changes to what channels deploy
```

If a commit landed just before the checks started failing, **revert it** and push.
Argo CD applies the revert within a few minutes (refresh the app to speed it up):

```bash
git revert <sha> && git push
kubectl -n argocd annotate application channel-lab argocd.argoproj.io/refresh=normal --overwrite
```

Do not wait for a root cause before reverting. Argo CD reporting the app as
Synced and Healthy does **not** mean the change is safe: it checks the cluster
matches Git, not that users get answers.

## 3. No recent change

```bash
kubectl -n channel-lab get pods,svc,endpointslices,ingress
kubectl -n channel-lab describe ingress whoami                 # backend Service and port
kubectl -n ingress-nginx logs ds/nginx-ingress-ingress-nginx-controller --tail=50
```

Look for: a Service `targetPort` that names no container port (the EndpointSlice then has no ports), no ready endpoints,
ingress controller errors, an expired certificate.

## 4. After

The alert resolves about 5 minutes after the checks pass again (the 5-minute
window has to clear). Write a postmortem for any page:
[template and examples](../postmortems/).
