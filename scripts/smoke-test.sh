#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────
# smoke-test.sh
# Checks that the cluster and platform work end to end.
# Run after `make up` (or use `make reset` to destroy, recreate and test).
#
#   scripts/smoke-test.sh              # cluster + platform
#   scripts/smoke-test.sh --cluster    # cluster checks only
# ─────────────────────────────────────────────────────────────
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_DIR="$ROOT_DIR/cluster"
CLUSTER_ONLY=false
[[ "${1:-}" == "--cluster" ]] && CLUSTER_ONLY=true

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; NC='\033[0m'
pass() { echo -e "${GREEN}✔ $1${NC}"; }
fail() { echo -e "${RED}✘ $1${NC}"; exit 1; }
info() { echo -e "${YELLOW}▶ $1${NC}"; }

for cmd in terraform kubectl docker curl jq; do
  command -v "$cmd" >/dev/null || fail "$cmd not found"
done

tf_out() { terraform -chdir="$CLUSTER_DIR" output -raw "$1"; }

KUBECONFIG="$(tf_out kubeconfig_path)" || fail "No cluster state. Run 'make up' first."
export KUBECONFIG
CLUSTER_NAME="$(tf_out cluster_name)"
EXPECTED_NODES="$(tf_out node_count)"
REGISTRY="$(tf_out registry_url)"
REGISTRY_CONTAINER="$(tf_out registry_container_name)"

# ── Cluster ───────────────────────────────────────────────────
info "Cluster: $CLUSTER_NAME"

kubectl wait --for=condition=Ready nodes --all --timeout=120s >/dev/null \
  || fail "Nodes are not Ready"
READY="$(kubectl get nodes --no-headers | grep -c ' Ready')"
[[ "$READY" -eq "$EXPECTED_NODES" ]] || fail "Expected $EXPECTED_NODES Ready nodes, found $READY"
pass "$READY/$EXPECTED_NODES nodes Ready"

[[ "$(kubectl get node "${CLUSTER_NAME}-control-plane" -o jsonpath='{.metadata.labels.ingress-ready}')" == true ]] \
  || fail "Control-plane node is missing the ingress-ready=true label"
pass "Control-plane labelled ingress-ready=true"

[[ -n "$(docker ps --filter "name=^${REGISTRY_CONTAINER}$" --filter status=running --format '{{.Names}}')" ]] \
  || fail "Registry container $REGISTRY_CONTAINER is not running"
curl -sf "http://$REGISTRY/v2/" >/dev/null || fail "Registry not reachable at $REGISTRY"
pass "Registry running at $REGISTRY"

kubectl -n kube-public get configmap local-registry-hosting >/dev/null \
  || fail "local-registry-hosting ConfigMap missing"
pass "local-registry-hosting ConfigMap present"

# Push an image from this machine, then make the cluster pull it.
# This proves the containerd hosts.toml wiring, not just the registry itself.
SMOKE_IMAGE="$REGISTRY/smoke/pause:latest"
docker pull -q registry.k8s.io/pause:3.10 >/dev/null
docker tag registry.k8s.io/pause:3.10 "$SMOKE_IMAGE"
docker push -q "$SMOKE_IMAGE" >/dev/null || fail "docker push to $REGISTRY failed"
kubectl delete pod registry-smoke --ignore-not-found --wait=true >/dev/null
kubectl run registry-smoke --image="$SMOKE_IMAGE" --restart=Never >/dev/null
if ! kubectl wait --for=condition=Ready pod/registry-smoke --timeout=90s >/dev/null; then
  kubectl describe pod registry-smoke | tail -15
  fail "Cluster could not pull $SMOKE_IMAGE from the local registry"
fi
kubectl delete pod registry-smoke --wait=false >/dev/null
pass "Cluster pulls images from the local registry"

if $CLUSTER_ONLY; then
  echo -e "\n${GREEN}All cluster checks passed.${NC}"
  exit 0
fi

# ── Platform ──────────────────────────────────────────────────
info "Platform"

wait_workloads() {
  local ns="$1"
  for kind in deployment daemonset statefulset; do
    for obj in $(kubectl -n "$ns" get "$kind" -o name 2>/dev/null); do
      kubectl -n "$ns" rollout status "$obj" --timeout=300s >/dev/null \
        || fail "$obj in $ns did not become ready"
    done
  done
  pass "All workloads ready in $ns"
}

ns_exists() { kubectl get namespace "$1" >/dev/null 2>&1; }


# Which ingress controller(s) should be serving (see docs/ingress-migration.md)
INGRESS_MODE="$(terraform -chdir="$ROOT_DIR/platform" output -raw ingress_mode 2>/dev/null || echo nginx)"
info "Ingress mode: $INGRESS_MODE"

case "$INGRESS_MODE" in
  nginx)   CONTROLLER_NAMESPACES=(ingress-nginx) ;;
  both)    CONTROLLER_NAMESPACES=(ingress-nginx traefik) ;;
  traefik) CONTROLLER_NAMESPACES=(traefik) ;;
  *)       fail "Unknown ingress mode: $INGRESS_MODE" ;;
esac

for ns in "${CONTROLLER_NAMESPACES[@]}" cert-manager argocd; do
  ns_exists "$ns" || fail "Namespace $ns is missing"
  wait_workloads "$ns"
done

# ── GitOps: Argo CD installs everything above the bootstrap layer ─────
info "GitOps: $(terraform -chdir="$ROOT_DIR/platform" output -raw gitops_source)"

app_state() {
  kubectl -n argocd get application "$1" \
    -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null || true
}
wait_app() {
  local name="$1" state=""
  for _ in $(seq 1 90); do   # up to 15 minutes: the first sync downloads charts
    state="$(app_state "$name")"
    [[ "$state" == "Synced/Healthy" ]] && { pass "Argo CD app $name: Synced, Healthy"; return 0; }
    sleep 10
  done
  kubectl -n argocd get applications || true
  kubectl -n argocd get application "$name" -o jsonpath='{.status.conditions}{"\n"}{.status.operationState.message}{"\n"}' || true
  fail "Argo CD app $name is '${state:-missing}', expected Synced/Healthy"
}

wait_app platform
APPS="$(terraform -chdir="$ROOT_DIR/platform" output -json gitops_applications | tr -d '[]"' | tr ',' ' ')"
for app in $APPS; do wait_app "$app"; done

has_app() { [[ " $APPS " == *" $1 "* ]]; }
MONITORING=false; has_app monitoring && MONITORING=true
$MONITORING && wait_workloads monitoring

# After cutover, ingress-nginx must really be gone, but its IngressClass must stay
if [[ "$INGRESS_MODE" == "traefik" ]]; then
  [[ -z "$(kubectl -n ingress-nginx get pods -o name 2>/dev/null)" ]] \
    || fail "ingress-nginx pods still running after cutover"
  pass "ingress-nginx removed"
fi
kubectl get ingressclass nginx >/dev/null || fail "IngressClass nginx is missing"
pass "IngressClass nginx present (owned by the ingress-classes release)"

kubectl wait --for=condition=Ready clusterissuer/local-ca --timeout=60s >/dev/null \
  || fail "ClusterIssuer local-ca is not Ready"
pass "ClusterIssuer local-ca Ready"

DEMO=false; has_app demo-app && DEMO=true
CHANNELS=(); for app in $APPS; do [[ "$app" == channel-* ]] && CHANNELS+=("${app#channel-}"); done
TRAEFIK=false
[[ "$INGRESS_MODE" != "nginx" ]] && TRAEFIK=true

$DEMO && wait_workloads demo

CERT_NAMESPACES=(argocd)
$MONITORING && CERT_NAMESPACES+=(monitoring)
$DEMO && CERT_NAMESPACES+=(demo)
$TRAEFIK && CERT_NAMESPACES+=(traefik)
for ch in "${CHANNELS[@]}"; do CERT_NAMESPACES+=("channel-$ch"); done
for ns in "${CERT_NAMESPACES[@]}"; do
  kubectl -n "$ns" wait --for=condition=Ready certificate --all --timeout=120s >/dev/null \
    || fail "Certificates in $ns are not Ready"
done
pass "Ingress certificates issued by local-ca"

# HTTPS through the ingress controller, verified against the lab's root CA
CA_FILE="$(mktemp)"
trap 'rm -f "$CA_FILE"' EXIT
kubectl -n cert-manager get secret local-ca-root -o jsonpath='{.data.ca\.crt}' | base64 -d >"$CA_FILE"

check_https() {
  local host="$1" path="$2" port="${3:-443}" label="${4:-}"
  local url code
  if [[ "$port" == "443" ]]; then url="https://$host$path"; else url="https://$host:$port$path"; fi
  for _ in $(seq 1 30); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA_FILE" \
      --resolve "$host:$port:127.0.0.1" "$url" || true)"
    [[ "$code" == "200" ]] && { pass "$url → 200 (trusted TLS)${label:+ via $label}"; return; }
    sleep 5
  done
  fail "$url returned $code${label:+ via $label}"
}

check_all_hosts() {
  local port="$1" label="$2"
  check_https argocd.localhost /healthz "$port" "$label"
  if $MONITORING; then
    check_https grafana.localhost /api/health "$port" "$label"
    check_https prometheus.localhost /-/ready "$port" "$label"
  fi
}

case "$INGRESS_MODE" in
  nginx)   check_all_hosts 443 ingress-nginx ;;
  both)
    check_all_hosts 443 ingress-nginx
    # Same Ingress objects, served by Traefik on the migration lane
    check_all_hosts "$(terraform -chdir="$ROOT_DIR/platform" output -raw traefik_https_port)" traefik
    ;;
  traefik) check_all_hosts 443 traefik ;;
esac

# ── Demo app: Ingress API vs Gateway API ─────────────────────
# Sends N requests and prints how many each version answered, e.g. "v1=31 v2=9"
count_versions() {
  local host="$1" port="$2" n="$3"; shift 3
  local v1=0 v2=0 body
  for _ in $(seq 1 "$n"); do
    body="$(curl -s --cacert "$CA_FILE" --resolve "$host:$port:127.0.0.1" "$@" "https://$host:$port/" || true)"
    case "$body" in
      *"Name: v1"*) v1=$((v1 + 1)) ;;
      *"Name: v2"*) v2=$((v2 + 1)) ;;
    esac
  done
  echo "v1=$v1 v2=$v2"
}

check_split() {
  local label="$1" host="$2" port="$3"
  local result v1 v2
  result="$(count_versions "$host" "$port" 60)"
  v1="${result#v1=}"; v1="${v1%% *}"; v2="${result##*v2=}"
  [[ "$v1" -gt 0 && "$v2" -gt 0 && "$v1" -gt "$v2" ]] \
    || fail "$label: expected mostly v1 with some v2, got $result"
  pass "$label: weighted split works ($result of 60)"
}

if $DEMO; then
  info "Demo: Ingress API vs Gateway API"

  # Ingress: stable route + canary Ingress with controller annotations
  check_https ingress-demo.localhost / 443 "Ingress API"
  check_split "Ingress canary (annotations)" ingress-demo.localhost 443
  if [[ "$INGRESS_MODE" == "both" ]]; then
    check_split "Ingress canary via Traefik's ingress-nginx provider" ingress-demo.localhost \
      "$(terraform -chdir="$ROOT_DIR/platform" output -raw traefik_https_port)"
  fi

  # Gateway API: needs Traefik
  if $TRAEFIK; then
    GW_HTTPS="$(terraform -chdir="$ROOT_DIR/platform" output -raw traefik_https_port)"
    GW_HTTP="$(terraform -chdir="$ROOT_DIR/platform" output -raw traefik_http_port)"
    GW=gateway-demo.localhost

    check_https "$GW" / "$GW_HTTPS" "Gateway API"

    result="$(count_versions "$GW" "$GW_HTTPS" 10 -H 'X-Version: v2')"
    [[ "$result" == "v1=0 v2=10" ]] || fail "Header match: expected only v2, got $result"
    pass "Gateway API header match: X-Version: v2 always reaches v2"

    check_split "Gateway API weights (80/20)" "$GW" "$GW_HTTPS"

    grep -qi '^X-Routed-By: gateway-api' \
      <<<"$(curl -s --cacert "$CA_FILE" --resolve "$GW:$GW_HTTPS:127.0.0.1" "https://$GW:$GW_HTTPS/")" \
      || fail "RequestHeaderModifier filter did not add X-Routed-By"
    pass "Gateway API filter: X-Routed-By header added"

    expected="301 https://$GW/"
    [[ "$GW_HTTPS" == 443 ]] || expected="301 https://$GW:$GW_HTTPS/"
    # Argo CD applies a mode change within seconds to minutes; give it time
    for _ in $(seq 1 36); do
      redirect="$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' \
        --resolve "$GW:$GW_HTTP:127.0.0.1" "http://$GW:$GW_HTTP/" || true)"
      [[ "$redirect" == "$expected" ]] && break
      sleep 5
    done
    [[ "$redirect" == "$expected" ]] || fail "HTTP→HTTPS redirect: got '$redirect'"
    pass "Gateway API redirect: http → $redirect"

    accepted="$(kubectl -n demo get httproute whoami \
      -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}')"
    [[ "$accepted" == "True" ]] || fail "HTTPRoute whoami not Accepted by the Gateway"
    pass "HTTPRoute accepted by traefik/traefik-gateway"
  fi
fi

# ── Supply chain: Kyverno policies (docs/supply-chain.md) ────
if has_app policies; then
  info "Supply chain policies (enforced in namespace secure-apps)"

  for pol in imagevalidatingpolicy/verify-image-signatures validatingpolicy/disallow-latest-tag \
             validatingpolicy/require-resources validatingpolicy/require-non-root; do
    ready=""
    for _ in $(seq 1 30); do
      ready="$(kubectl get "$pol" -o jsonpath='{.status.conditionStatus.ready}' 2>/dev/null || true)"
      [[ "$ready" == true ]] && break
      sleep 5
    done
    [[ "$ready" == true ]] || fail "Kyverno policy $pol is not ready"
  done
  pass "4 Kyverno policies ready (webhooks configured)"

  # A pod that passes every rule unless a variant breaks one on purpose
  pod_yaml() {
    local image="$1" variant="${2:-}"
    local resources='resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 32Mi}}'
    local sc='securityContext: {runAsNonRoot: true, allowPrivilegeEscalation: false}'
    [[ "$variant" == no-resources ]] && resources='resources: {}'
    [[ "$variant" == root ]] && sc='securityContext: {allowPrivilegeEscalation: false}'
    printf 'apiVersion: v1\nkind: Pod\nmetadata: {name: smoke, namespace: secure-apps}\nspec:\n  containers:\n    - name: app\n      image: %s\n      %s\n      %s\n' \
      "$image" "$resources" "$sc"
  }
  # Server-side dry run: goes through admission (Kyverno) without creating anything
  admit() { pod_yaml "$@" | kubectl apply --dry-run=server -o jsonpath='{.spec.containers[0].image}' -f - 2>&1 || true; }
  expect_denied() {
    local label="$1" message="$2"; shift 2
    local out; out="$(admit "$@")"
    [[ "$out" == *"$message"* ]] || fail "$label: expected a denial mentioning '$message', got: $out"
    pass "$label: denied"
  }

  SIGNED=gcr.io/distroless/static-debian12:nonroot
  out="$(admit "$SIGNED")"
  [[ "$out" == "$SIGNED@sha256:"* ]] || fail "signed image was not admitted: $out"
  pass "signed image admitted and pinned to the verified digest (${out#*@})"

  expect_denied "unsigned image (busybox)" "not signed by a trusted publisher" busybox:1.37
  expect_denied "latest tag" "not latest" gcr.io/distroless/static-debian12:latest
  expect_denied "no resource requests" "cpu and memory requests" "$SIGNED" no-resources
  expect_denied "may run as root" "runAsNonRoot" "$SIGNED" root
fi

# ── Service mesh: Istio ambient (docs/service-mesh.md) ───────
if has_app mesh-demo; then
  info "Service mesh (Istio ambient)"
  wait_workloads istio-system
  kubectl -n mesh-demo wait gateway/waypoint --for=condition=Programmed --timeout=180s >/dev/null \
    || fail "waypoint Gateway not Programmed"
  wait_workloads mesh-demo
  wait_workloads mesh-outside

  # HTTP status of a request made from inside a pod; 000 means the connection failed
  call() {
    local ns="$1" from="$2"; shift 2
    kubectl -n "$ns" exec "deploy/$from" -- curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" 2>/dev/null || true
  }
  expect_code() {
    local want="$1" label="$2"; shift 2
    local got; got="$(call "$@")"
    [[ "$got" == "$want" ]] || fail "$label: expected HTTP $want, got $got"
    pass "$label"
  }

  # The first request may race the mesh config reaching ztunnel and the waypoint
  code=""
  for _ in $(seq 1 30); do
    code="$(call mesh-demo client http://backend/)"
    [[ "$code" == 200 ]] && break
    sleep 5
  done
  [[ "$code" == 200 ]] || fail "client → backend: expected 200, got $code"
  pass "client → backend through ztunnel (mTLS) and the waypoint: 200"

  expect_code 403 "L7 policy: POST from client denied by the waypoint" mesh-demo client -X POST http://backend/
  expect_code 403 "identity policy: intruder service account denied" mesh-demo intruder http://backend/
  expect_code 403 "no bypass: intruder calling backend-v1 directly denied" mesh-demo intruder http://backend-v1/
  expect_code 000 "STRICT mTLS: plaintext from outside the mesh refused" mesh-outside outsider http://backend.mesh-demo/
  expect_code 504 "timeout: request over 2s cut by the route" mesh-demo client "http://backend/?wait=3s"

  names() {  # n requests from client, prints "v1=.. v2=.."
    kubectl -n mesh-demo exec deploy/client -- sh -c \
      "for i in \$(seq $1); do curl -s --max-time 5 $2 http://backend/ | grep '^Name:'; done" 2>/dev/null \
      | awk '{c[$2]++} END {printf "v1=%d v2=%d", c["v1"], c["v2"]}'
  }
  result="$(names 10 "-H x-version:v2")"
  [[ "$result" == "v1=0 v2=10" ]] || fail "header route: expected only v2, got $result"
  pass "HTTPRoute header match: x-version: v2 always reaches v2"
  result="$(names 60 "")"
  v1="${result#v1=}"; v1="${v1%% *}"; v2="${result##*v2=}"
  [[ "$v1" -gt "$v2" && "$v2" -gt 0 ]] || fail "weighted route: expected mostly v1 with some v2, got $result"
  pass "HTTPRoute weights 90/10 inside the mesh ($result of 60)"
fi

# ── Release channels (GitOps) ────────────────────────────────
if [[ ${#CHANNELS[@]} -gt 0 ]]; then
  info "Release channels"
  for ch in "${CHANNELS[@]}"; do
    file="$ROOT_DIR/gitops/channels/$ch.yaml"
    version="$(awk '/^version:/ {print $2}' "$file")"
    [[ "$(awk '/^name:/ {print $2}' "$file")" == "$ch" ]] || fail "$file: name must match the file name"
    wait_workloads "channel-$ch"
    image="$(kubectl -n "channel-$ch" get deploy whoami -o jsonpath='{.spec.template.spec.containers[0].image}')"
    [[ "$image" == *":$version" ]] || fail "channel $ch runs $image, Git pins $version"
    body="$(curl -s --cacert "$CA_FILE" --resolve "$ch.channels.localhost:443:127.0.0.1" "https://$ch.channels.localhost/")"
    [[ "$body" == *"Name: $ch@$version"* ]] || fail "https://$ch.channels.localhost did not answer as $ch@$version"
    pass "channel $ch serves $version, as pinned in gitops/channels/$ch.yaml"
  done
fi

# ── SLO monitoring (docs/observability.md) ───────────────────
if has_app slo; then
  info "SLO monitoring"
  prom() {
    curl -s --cacert "$CA_FILE" --resolve prometheus.localhost:443:127.0.0.1 \
      "https://prometheus.localhost/api/v1/$1" "${@:2}"
  }
  query() { prom query --data-urlencode "query=$1" | jq -r '.data.result[0].value[1] // "none"'; }

  groups="$(prom rules | jq -r '[.data.groups[].name] | join(" ")')"
  for g in channel-availability.rules channel-availability.alerts argocd.alerts; do
    [[ " $groups " == *" $g "* ]] || fail "Prometheus has not loaded rule group $g (has: $groups)"
  done
  pass "Prometheus loaded the SLO and Argo CD rule groups"

  if [[ ${#CHANNELS[@]} -gt 0 ]]; then
    passing=""
    for _ in $(seq 1 40); do   # the first checks run within a minute of the Probe objects
      passing="$(query 'count(probe_success{job="channel-availability"} == 1)')"
      [[ "$passing" == "${#CHANNELS[@]}" ]] && break
      sleep 10
    done
    [[ "$passing" == "${#CHANNELS[@]}" ]] \
      || fail "Synthetic checks: expected ${#CHANNELS[@]} passing, Prometheus has $passing"
    pass "Synthetic checks pass for ${CHANNELS[*]} (through the ingress controller)"
  fi

  apps_seen="none"
  for _ in $(seq 1 30); do
    apps_seen="$(query 'count(argocd_app_info)')"
    [[ "$apps_seen" != none ]] && break
    sleep 10
  done
  [[ "$apps_seen" != none ]] || fail "Prometheus has no argocd_app_info: Argo CD metrics are not scraped"
  pass "Argo CD metrics scraped ($apps_seen apps)"

  firing="$(prom alerts | jq -r '[.data.alerts[] | select(.state == "firing") | .labels.alertname
    | select(test("^(ChannelAvailability|ChannelProbes|ArgoCDApp)"))] | unique | join(", ")')"
  [[ -z "$firing" ]] || fail "Lab alerts firing on a fresh lab: $firing"
  pass "No lab alerts firing"
fi

echo -e "\n${GREEN}All checks passed.${NC}"
