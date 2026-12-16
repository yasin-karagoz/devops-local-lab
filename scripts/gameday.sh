#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────
# gameday.sh
# A scripted game day (docs/game-day.md):
#   1. push a bad commit to the branch Argo CD follows
#   2. wait for users to see errors and for the SLO page to fire
#   3. mitigate the GitOps way: git revert, push, let Argo CD sync
#   4. wait for recovery and for the page to resolve
# and write the timeline to gameday-report.md.
#
# Needs a running lab with monitoring and channels (make up), with Argo CD
# following a branch you can push to:
#   make up TF_VAR_gitops_repo_url=https://github.com/<you>/devops-local-lab.git \
#           TF_VAR_gitops_revision=<branch>
#
# Your working copy is not touched: the bad commit and the revert are made in
# a temporary worktree. If the script stops early, it pushes the revert anyway.
#
# Environment:
#   GAMEDAY_REMOTE          git remote or URL to push to (default: origin)
#   GAMEDAY_REPORT          report path (default: gameday-report.md)
#   GAMEDAY_DETECT_TIMEOUT  seconds to wait for the page (default: 1200)
# ─────────────────────────────────────────────────────────────
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMOTE="${GAMEDAY_REMOTE:-origin}"
REPORT="${GAMEDAY_REPORT:-$ROOT_DIR/gameday-report.md}"
DETECT_TIMEOUT="${GAMEDAY_DETECT_TIMEOUT:-1200}"
ALERT=ChannelAvailabilityFastBurn
FAULT_FILE=charts/channel-app/templates/app.yaml
GOOD_PORT='- {name: http, port: 80, targetPort: http}'
BAD_PORT='- {name: web, port: 80, targetPort: web}'

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; NC='\033[0m'
pass() { echo -e "${GREEN}✔ $1${NC}"; }
fail() { echo -e "${RED}✘ $1${NC}"; exit 1; }
info() { echo -e "${YELLOW}▶ $1${NC}"; }

for cmd in terraform kubectl curl git jq; do
  command -v "$cmd" >/dev/null || fail "$cmd not found"
done

KUBECONFIG="$(terraform -chdir="$ROOT_DIR/cluster" output -raw kubeconfig_path)" || fail "No lab. Run 'make up' first."
export KUBECONFIG

SOURCE="$(terraform -chdir="$ROOT_DIR/platform" output -raw gitops_source)"
BRANCH="${SOURCE##*@}"
[[ "$BRANCH" =~ ^[0-9a-f]{40}$ ]] \
  && fail "Argo CD follows a commit ($BRANCH). The game day needs a branch: make up TF_VAR_gitops_revision=<branch>"

APPS="$(terraform -chdir="$ROOT_DIR/platform" output -json gitops_applications | jq -r '.[]')"
grep -qx slo <<<"$APPS" || fail "The game day needs monitoring (install_monitoring=true)"
CHANNELS=()
for app in $APPS; do [[ "$app" == channel-* ]] && CHANNELS+=("${app#channel-}"); done
[[ ${#CHANNELS[@]} -gt 0 ]] || fail "The game day needs the release channels (install_channels=true)"

CA_FILE="$(mktemp)"
kubectl -n cert-manager get secret local-ca-root -o jsonpath='{.data.ca\.crt}' | base64 -d >"$CA_FILE"

# ── Helpers ───────────────────────────────────────────────────
# Prometheus instant query; $2 is a jq filter over the response
prom() {
  curl -s --cacert "$CA_FILE" --resolve prometheus.localhost:443:127.0.0.1 \
    https://prometheus.localhost/api/v1/query --data-urlencode "query=$1" | jq -r "$2" 2>/dev/null || true
}
alert_state() {  # firing, pending or empty
  prom "ALERTS{alertname=\"$ALERT\"}" \
    '[.data.result[].metric.alertstate] | if any(. == "firing") then "firing" elif length > 0 then "pending" else "" end'
}

# What a user sees: HTTP status per channel, e.g. "lab=200 dev=503 prod=200"
user_view() {
  local ch code out=""
  for ch in "${CHANNELS[@]}"; do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 --cacert "$CA_FILE" \
      --resolve "$ch.channels.localhost:443:127.0.0.1" "https://$ch.channels.localhost/" || true)"
    out+="$ch=$code "
  done
  echo "${out% }"
}
all_ok() { [[ "$(user_view)" != *"="[!2]* ]]; }

app_states() {
  local ch out=""
  for ch in "${CHANNELS[@]}"; do
    out+="channel-$ch $(kubectl -n argocd get application "channel-$ch" \
      -o jsonpath='{.status.sync.status}/{.status.health.status}'), "
  done
  echo "${out%, }"
}

# Ask Argo CD to look at Git now, then wait until every channel runs $1
deploy_and_wait() {
  local sha="$1" ch rev state
  for ch in "${CHANNELS[@]}"; do
    kubectl -n argocd annotate application "channel-$ch" argocd.argoproj.io/refresh=normal --overwrite >/dev/null
  done
  for ch in "${CHANNELS[@]}"; do
    for _ in $(seq 1 120); do
      rev="$(kubectl -n argocd get application "channel-$ch" -o jsonpath='{.status.sync.revision}')"
      state="$(kubectl -n argocd get application "channel-$ch" -o jsonpath='{.status.sync.status}')"
      [[ "$rev" == "$sha" && "$state" == Synced ]] && continue 2
      sleep 5
    done
    fail "channel-$ch did not sync $sha within 10 minutes"
  done
}

# Timeline: one row per event, in UTC
START_DATE="$(date -u +%Y-%m-%d)"
TIMELINE=""
# Event times are kept in T_<key> variables (bash 3.2 on macOS has no associative arrays)
mark() {
  local key="$1"; shift
  printf -v "T_$key" '%s' "$(date -u +%s)"
  TIMELINE+="| $(date -u +%H:%M:%S) | $* |"$'\n'
  info "$*"
}
mins() {
  local from="T_$1" to="T_$2"
  local s=$(( ${!to} - ${!from} ))
  printf '%dm %02ds' $((s / 60)) $((s % 60))
}

# ── Worktree and safety net ───────────────────────────────────
WT="$(mktemp -d)"
INJECTED=false; REVERTED=false
cleanup() {
  if $INJECTED && ! $REVERTED; then
    echo "Stopped before the revert: pushing it now so $BRANCH is healthy again"
    git -C "$WT" revert --no-edit HEAD >/dev/null && git -C "$WT" push -q "$REMOTE" "HEAD:refs/heads/$BRANCH" || true
  fi
  git -C "$ROOT_DIR" worktree remove --force "$WT" >/dev/null 2>&1 || true
  rm -f "$CA_FILE"
}
trap cleanup EXIT

git -C "$ROOT_DIR" fetch -q "$REMOTE" "$BRANCH"
git -C "$ROOT_DIR" worktree add -q --detach "$WT" FETCH_HEAD
BASE="$(git -C "$WT" rev-parse HEAD)"
grep -qF -- "$GOOD_PORT" "$WT/$FAULT_FILE" || fail "$FAULT_FILE on $BRANCH does not look as expected"

# ── 1. Preflight: everything healthy before we break it ──────
info "Game day on $SOURCE, channels: ${CHANNELS[*]}"
deploy_and_wait "$BASE"
all_ok || fail "Channels are not healthy before the game day: $(user_view)"
for _ in $(seq 1 60); do
  [[ "$(prom 'count(probe_success{job="channel-availability"} == 1)' '.data.result[0].value[1] // "0"')" == "${#CHANNELS[@]}" ]] && break
  sleep 5
done
[[ "$(prom 'count(probe_success{job="channel-availability"} == 1)' '.data.result[0].value[1] // "0"')" == "${#CHANNELS[@]}" ]] \
  || fail "Synthetic checks are not all passing in Prometheus"
[[ -z "$(alert_state)" ]] || fail "$ALERT is already active"
pass "Preflight: ${CHANNELS[*]} healthy, checks passing, no page"

# ── 2. Inject the fault ──────────────────────────────────────
# A plausible change: rename the port to "web" in the Service but not in the
# Deployment. The pods stay ready (their probe uses the container port "http"),
# but the Service's targetPort now names a port no container has, so it has no
# endpoints. (Renaming only the Service port name is not enough: ingress-nginx
# also matches the Ingress backend port against the Service's targetPort.)
sed "s/$GOOD_PORT/$BAD_PORT/" "$WT/$FAULT_FILE" >"$WT/$FAULT_FILE.new" && mv "$WT/$FAULT_FILE.new" "$WT/$FAULT_FILE"
git -C "$WT" commit -q -am "Game day: rename the whoami Service port to web"
BAD="$(git -C "$WT" rev-parse HEAD)"
INJECTED=true
git -C "$WT" push -q "$REMOTE" "HEAD:refs/heads/$BRANCH"
mark inject "Bad commit \`${BAD:0:7}\` pushed: Service port and targetPort renamed \`http\` → \`web\`"

deploy_and_wait "$BAD"
mark deployed "Argo CD synced \`${BAD:0:7}\` to every channel. Argo CD reports: $(app_states)"

# ── 3. Detect ────────────────────────────────────────────────
SEEN_IMPACT=false; SEEN_PROM=false; SEEN_PENDING=false; FIRED=false
for i in $(seq 1 $((DETECT_TIMEOUT / 5))); do
  # Progress every minute, so a game day that does not page can be read from the log
  (( i % 12 == 0 )) && echo "  $(date -u +%H:%M:%S) users: $(user_view); checks: $(prom 'probe_success{job="channel-availability"}' \
    '[.data.result[] | "\(.metric.channel)=\(.value[1])"] | join(" ")'); 5m error ratio: $(prom 'channel:probe_error_ratio:rate5m' \
    '[.data.result[] | "\(.metric.channel)=\(.value[1] | tonumber | . * 100 | round)%"] | join(" ")')"
  if ! $SEEN_IMPACT && ! all_ok; then
    SEEN_IMPACT=true; mark impact "Users see errors: $(user_view)"
  fi
  # A fault that breaks nothing tests nothing (the first version of this game day did that)
  if ! $SEEN_IMPACT && (( i * 5 >= 300 )); then
    fail "The fault caused no user-visible errors in 5 minutes, so there is nothing to detect. Check the scenario (docs/game-day.md)."
  fi
  if ! $SEEN_PROM && [[ "$(prom 'min(probe_success{job="channel-availability"})' '.data.result[0].value[1] // ""')" == 0 ]]; then
    SEEN_PROM=true; mark prom "Prometheus records failed synthetic checks"
  fi
  state="$(alert_state)"
  if ! $SEEN_PENDING && [[ -n "$state" ]]; then
    SEEN_PENDING=true; mark pending "\`$ALERT\` pending (both burn-rate windows over 14.4× budget)"
  fi
  if [[ "$state" == firing ]]; then
    FIRED=true
    firing_channels="$(prom "ALERTS{alertname=\"$ALERT\",alertstate=\"firing\"}" '[.data.result[].metric.channel] | sort | join(", ")')"
    mark firing "\`$ALERT\` firing for: $firing_channels. Argo CD still reports: $(app_states)"
    break
  fi
  sleep 5
done
$FIRED || fail "$ALERT did not fire within ${DETECT_TIMEOUT}s"

# ── 4. Mitigate: revert in Git ───────────────────────────────
git -C "$WT" revert --no-edit HEAD >/dev/null
REVERT="$(git -C "$WT" rev-parse HEAD)"
git -C "$WT" push -q "$REMOTE" "HEAD:refs/heads/$BRANCH"
REVERTED=true
mark revert "Mitigation: \`git revert\` pushed as \`${REVERT:0:7}\`"
deploy_and_wait "$REVERT"
mark synced "Argo CD synced the revert to every channel"

# ── 5. Recover ───────────────────────────────────────────────
for _ in $(seq 1 120); do all_ok && break; sleep 5; done
all_ok || fail "Channels did not recover: $(user_view)"
mark recovered "Users get 200 again: $(user_view)"
for _ in $(seq 1 180); do [[ -z "$(alert_state)" ]] && break; sleep 5; done
[[ -z "$(alert_state)" ]] || fail "$ALERT did not resolve within 15 minutes"
mark resolved "\`$ALERT\` resolved"

# ── Report ───────────────────────────────────────────────────
cat >"$REPORT" <<EOF
# Game day report: $START_DATE

Argo CD source: \`$SOURCE\`. Channels: ${CHANNELS[*]}.
Fault: \`$FAULT_FILE\`, the Service's port name and targetPort renamed from \`http\` to \`web\`; the container port is still \`http\`.

| Time (UTC) | Event |
|---|---|
$TIMELINE
| Measure | Value |
|---|---|
| Bad commit synced → users see errors | $(mins deployed impact) |
| Bad commit synced → page fires (time to detect) | $(mins deployed firing) |
| Page fires → revert synced (time to mitigate, scripted) | $(mins firing synced) |
| User-visible impact | $(mins impact recovered) |
| Page fires → page resolves | $(mins firing resolved) |
EOF
echo
cat "$REPORT"
pass "Game day complete. Report: $REPORT"
