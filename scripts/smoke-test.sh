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

for cmd in terraform kubectl docker curl; do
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

kubectl get node "${CLUSTER_NAME}-control-plane" -o jsonpath='{.metadata.labels.ingress-ready}' | grep -q true \
  || fail "Control-plane node is missing the ingress-ready=true label"
pass "Control-plane labelled ingress-ready=true"

docker ps --filter "name=^${REGISTRY_CONTAINER}$" --filter status=running --format '{{.Names}}' | grep -q . \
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

MONITORING=false
kubectl get namespace monitoring >/dev/null 2>&1 && MONITORING=true

for ns in ingress-nginx cert-manager argocd; do wait_workloads "$ns"; done
$MONITORING && wait_workloads monitoring

kubectl wait --for=condition=Ready clusterissuer/local-ca --timeout=60s >/dev/null \
  || fail "ClusterIssuer local-ca is not Ready"
pass "ClusterIssuer local-ca Ready"

CERT_NAMESPACES=(argocd)
$MONITORING && CERT_NAMESPACES+=(monitoring)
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
  local host="$1" path="$2"
  local code
  for _ in $(seq 1 30); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA_FILE" \
      --resolve "$host:443:127.0.0.1" "https://$host$path" || true)"
    [[ "$code" == "200" ]] && { pass "https://$host$path → 200 (trusted TLS)"; return; }
    sleep 5
  done
  fail "https://$host$path returned $code"
}

check_https argocd.localhost /healthz
if $MONITORING; then
  check_https grafana.localhost /api/health
  check_https prometheus.localhost /-/ready
fi

echo -e "\n${GREEN}All checks passed.${NC}"
