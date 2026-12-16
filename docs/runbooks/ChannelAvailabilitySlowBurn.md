# ChannelAvailabilitySlowBurn

**Severity:** warning (ticket). **Source:** [`charts/slo`](../../charts/slo/templates/rules.yaml).

More than 6% of a channel's checks failed over both the last 30 minutes and the
last 6 hours. Nothing is fully down, but the channel is using its 30-day error
budget about six times faster than it can afford.

This is not urgent; it should be looked at during working hours.

## What to check

- **Intermittent failures:** `probe_success{job="channel-availability", channel="<channel>"}`
  over the last 6h. Failures in bursts point to restarts or rollouts; a steady trickle
  points to a flaky dependency or a timeout close to the limit.
- **Slow responses:** `probe_duration_seconds{job="channel-availability"}`. The check
  times out after 5 seconds.
- **Restarts:** `kubectl -n channel-<channel> get pods` (RESTARTS column) and
  `kubectl -n channel-<channel> get events --sort-by=.lastTimestamp`.
- **Ingress controller:** restarts or errors in its logs affect every channel at once.

If the fast-burn alert also fired, follow [ChannelAvailabilityFastBurn](ChannelAvailabilityFastBurn.md) first.
