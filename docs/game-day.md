# Game day: a bad commit, a page and a revert

A game day breaks something on purpose to check that detection and recovery work
as designed. This one is scripted ([`scripts/gameday.sh`](../scripts/gameday.sh))
and runs in CI on every push, so the alerting and the GitOps rollback path are
tested as often as the code.

## The scenario

A change renames the Service port of the channel app from `http` to `web`:

```diff
 # charts/channel-app/templates/app.yaml (Service)
-    - {name: http, port: 80, targetPort: http}
+    - {name: web, port: 80, targetPort: http}
```

It looks harmless, and every low-level check stays green: the pods are ready, the
Deployment is fine and Argo CD applies the change without an error. But the
Ingress still sends traffic to port `http`, which no longer exists, so every
request fails. Because the chart is shared, all channels break at once.

## What the script does

| Step | How |
|---|---|
| Preflight | Every channel serves 200, every synthetic check passes in Prometheus, no page active |
| Inject | Commits the change in a temporary worktree and pushes it to the branch Argo CD follows |
| Deploy | Asks Argo CD to refresh, waits until every channel runs the bad commit, records what Argo CD reports |
| Detect | Polls what users see, what Prometheus sees and the alert state until `ChannelAvailabilityFastBurn` fires |
| Mitigate | `git revert`, push, wait for Argo CD to sync the revert |
| Recover | Waits for 200s, then for the page to resolve |
| Report | Writes the timeline and durations to `gameday-report.md` |

Your working copy is never touched. If the script stops halfway (Ctrl-C, a
timeout), it pushes the revert before it exits.

In CI the `gameday` job pushes a temporary `gameday/<run>` branch, brings the lab
up following that branch, runs the game day, publishes the report in the job
summary and as an artifact, and deletes the branch. It does not run on pull
requests, whose token cannot push.

## Run it yourself

Argo CD has to follow a branch you can push to, for example on your fork:

```bash
git switch -c gameday && git push -u origin gameday
make up TF_VAR_gitops_repo_url=https://github.com/<you>/devops-local-lab.git TF_VAR_gitops_revision=gameday
make test
make gameday
```

Expect 15–25 minutes: the page waits until both burn-rate windows agree
([observability.md](observability.md)), and resolves once the 5-minute window is clean.

## What it teaches

- **Green deploys are not proof.** Argo CD reports Synced and Healthy for the whole
  outage: it checks that the cluster matches Git and that resources are healthy,
  not that users get answers. Only a check from the user's side catches this.
- **Revert first, debug later.** With GitOps the rollback is an ordinary commit,
  reviewed and recorded like any other.
- **Shared charts skip promotion.** Channels pin the image version, but every
  channel renders the same chart from the same branch, so a chart change reaches
  prod together with lab. See the postmortem for the follow-up.

## Postmortems

- [2026-12-16: Service port rename breaks every release channel](postmortems/2026-12-16-service-port-rename.md)
