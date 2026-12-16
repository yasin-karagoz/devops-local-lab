# 2026-12-16: Service port rename breaks every release channel

**Status:** final. **Type:** game day (scripted, [CI run 49834422460](https://github.com/yasin-karagoz/devops-local-lab/actions/runs/49834422460)).
**Severity:** page (`ChannelAvailabilityFastBurn`).

This was a planned failure in the lab, run by [`scripts/gameday.sh`](../../scripts/gameday.sh).
It is written up like a real incident because the point of a game day is to find
what the real one would expose.

## Summary

A commit renamed the channel app's Service port and `targetPort` from `http` to
`web`, without renaming the container port. Argo CD applied it to all three
release channels within seconds. The Service then had no endpoints, and every
request to every channel returned 503 for 2 minutes 49 seconds. The SLO page
fired 2 minutes 41 seconds after the bad commit was synced; a `git revert`
fixed it 8 seconds later. Throughout, Argo CD reported every channel as Synced and Healthy.

## Impact

- `https://{lab,dev,prod}.channels.localhost`: 100% of requests failed with 503 from 15:42:10 to 15:44:59 UTC.
- Error budget: 169 seconds of full outage is about 0.65% of each channel's 30-day budget at a 99% objective.

## Timeline (UTC)

From the report the script generated ([job summary](https://github.com/yasin-karagoz/devops-local-lab/actions/runs/49834422460)):

| Time | Event |
|---|---|
| 15:42:04 | Bad commit `f715ea8` pushed to the branch Argo CD follows |
| 15:42:10 | Argo CD synced `f715ea8` to every channel. Argo CD reports channel-dev, channel-lab, channel-prod: **Synced/Healthy** |
| 15:42:10 | Users see errors: dev=503 lab=503 prod=503 |
| 15:42:20 | Prometheus records failed synthetic checks |
| 15:42:50 | `ChannelAvailabilityFastBurn` pending |
| 15:44:51 | `ChannelAvailabilityFastBurn` firing for dev, lab, prod. Argo CD still reports Synced/Healthy |
| 15:44:53 | Mitigation: `git revert` pushed as `54e2dea` |
| 15:44:58 | Argo CD synced the revert to every channel |
| 15:44:59 | Users get 200 again |
| 15:49:50 | `ChannelAvailabilityFastBurn` resolved |

| Measure | Value |
|---|---|
| Bad commit synced → users see errors | 0m 00s |
| Bad commit synced → page fires | 2m 41s |
| Page fires → revert synced (scripted, no human delay) | 0m 07s |
| User-visible impact | 2m 49s |
| Page fires → page resolves | 4m 59s |

## Detection

The synthetic checks were the first and only signal. They saw the failure within
one check interval (15s) and the page followed the designed path: pending once
both burn-rate windows crossed 14.4× the budget, firing 2 minutes later.

Nothing else noticed. The pods stayed ready (their readiness probe uses the
container port, which was unchanged), the Deployments were fine, and Argo CD's
health checks do not look at whether a Service has endpoints.

**Detection was faster than it would be on a long-running system.** The lab was
minutes old, so the 1-hour window had little good history and crossed the
threshold almost at once. With a full hour of good history, a total outage needs
about 9 minutes of failures to push the 1-hour error ratio over 14.4%, plus the
2-minute `for`: roughly 11 minutes to page.

## Trigger and root cause

**Trigger:** a commit to `charts/channel-app/templates/app.yaml` that renamed
the Service port and `targetPort` to `web` while the container port stayed `http`.

**Why it became an outage:**

1. A Service `targetPort` given by name must match a container port name. When
   it matches none, the Service has no usable endpoints. Nothing rejects this at
   apply time: it is a valid object.
2. All channels render the same chart from the same Git revision. Channels pin
   the *image* version, but not the chart, so a chart change skips the
   lab → dev → prod promotion and reaches every channel at once.
3. Nothing before production checked that the rendered Service and Deployment
   agree.

## What went well

- The SLO alert fired for the right reason (users failing), on all three channels, with a runbook link.
- Rolling back was an ordinary commit: reviewed, recorded and applied by the same GitOps path as the change.

## What went badly

- Argo CD reported Synced/Healthy for the whole outage. Anyone using Argo CD as a deploy dashboard would have seen a clean rollout.
- One chart change hit prod at the same moment as lab.

## Where we got lucky

- The first version of this game day (a rename of the Service port *name* only)
  caused no outage at all: ingress-nginx matches an Ingress backend port against
  the Service port's number, name **or targetPort**, and the targetPort was
  still `http`. That variant passed only because of this fallback in the
  controller. A different controller, or a different rename, would have broken it.

## Action items

| Action | Type | Status |
|---|---|---|
| Stop a game day that causes no user-visible errors within 5 minutes, with a clear message, instead of waiting 20 minutes for a page that cannot fire | detect (process) | Done (`scripts/gameday.sh`) |
| CI check on rendered charts: every Service `targetPort` given by name matches a container port in the workload it selects | prevent | Open |
| Promote chart changes through the channels like versions: pin each channel's chart revision in its `gitops/channels/<name>.yaml` | prevent | Open |
| Argo CD custom health check: a Service with a selector but no ready endpoints is Degraded | detect | Open |
| Request-based SLI from ingress metrics alongside the synthetic checks, for faster detection on long-running clusters | detect | Open |
