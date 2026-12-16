# Observability: SLOs, burn-rate alerts and runbooks

The lab measures what a user of a release channel sees, alerts on how fast that
uses up an error budget, and gives every alert a runbook. Everything is in
[`charts/slo`](../charts/slo/), deployed by Argo CD as the `slo` app, and tested
three ways: unit tests for the rules, the smoke test, and a game day in CI
([game-day.md](game-day.md)).

```
 blackbox exporter ──HTTPS, Host: lab.channels.localhost──► ingress controller ──► Ingress ──► Service ──► whoami
        │  probe_success (0 or 1) every 15s, per channel
        ▼
 Prometheus ── recording rules: error ratio over 5m, 30m, 1h, 6h
            ── alerts: fast burn (page), slow burn (ticket), checks missing, Argo CD app unhealthy / out of sync
            ──► Alertmanager
```

## The SLI: synthetic checks through the real path

Each channel gets a check every 15 seconds. The check is an HTTPS request to the
ingress controller's Service with the channel's `Host` header and SNI, so it
takes the same route as a user's request: ingress controller, Ingress rule,
Service, pod. It passes only on HTTP 200 **and** a body that names the right
channel (`Name: lab@...`), so traffic routed to the wrong app also counts as a
failure.

Why synthetic checks and not request metrics? The channels have no real users.
Request-based SLIs (5xx ratio from the ingress controller) are better when there
is traffic, and they are the next step once the lab has a load generator. The
burn-rate alerts would stay the same: only the recording rules change.

Why not use pod readiness or Argo CD health? Because they can all be green while
users get errors. The game day shows this on purpose.

## The SLO and the alerts

Objective: **99% of checks succeed** over 30 days, so the error budget is 1%.
The alerts follow the multiwindow, multi-burn-rate pattern from the Google SRE
Workbook ("Alerting on SLOs"):

| Alert | Condition | for | Severity | Means |
|---|---|---|---|---|
| `ChannelAvailabilityFastBurn` | error ratio over 5m **and** 1h above 14.4 × budget (14.4%) | 2m | critical (page) | At this rate the month's budget is gone in about 2 days |
| `ChannelAvailabilitySlowBurn` | error ratio over 30m **and** 6h above 6 × budget (6%) | 15m | warning (ticket) | A slower leak that still empties the budget in about 5 days |
| `ChannelProbesMissing` | no `probe_success` series at all | 10m | warning | The measurement is broken, so the SLO alerts cannot fire |
| `ArgoCDAppUnhealthy` | `argocd_app_info{health_status!="Healthy"}` | 15m | warning | An app stayed Degraded, Missing or Progressing |
| `ArgoCDAppOutOfSync` | `argocd_app_info{sync_status!="Synced"}` | 15m | warning | The cluster has not matched Git for 15 minutes |

Two windows per alert: the long window makes sure the problem is real, not a blip;
the short window makes the alert resolve soon after the fix, instead of an hour later.

Every alert has a `runbook_url` that points to [`docs/runbooks/`](runbooks/).

## Tests

| Test | What it proves | Where |
|---|---|---|
| `make test-alerts` | promtool unit tests: a real outage pages within minutes, a 1-minute blip does not, slow burn needs both windows, missing checks alert, Argo CD alerts fire after 15m | [`tests/alerts/slo-test.yaml`](../tests/alerts/slo-test.yaml), CI `lint` job |
| `make test` | On a running lab: rule groups loaded, every channel's check passing, Argo CD metrics scraped, no lab alert firing | [`scripts/smoke-test.sh`](../scripts/smoke-test.sh), CI `e2e` job |
| `make gameday` | A bad commit breaks the channels, the page fires, `git revert` fixes it, the page resolves | [`scripts/gameday.sh`](../scripts/gameday.sh), CI `gameday` job |

## Try it

```bash
make up
make test-alerts                       # needs promtool and yq
open https://prometheus.localhost/alerts
```

PromQL to start from:

```promql
probe_success{job="channel-availability"}          # each check, per channel
channel:probe_error_ratio:rate5m                   # share of failed checks, last 5m
ALERTS{alertstate="firing"}
```

## Not done yet

- Grafana dashboards as code (SLO, error budget remaining)
- Alertmanager routing to a real receiver; today alerts are visible in Prometheus and Alertmanager only
- Request-based SLIs from ingress metrics, with a load generator
