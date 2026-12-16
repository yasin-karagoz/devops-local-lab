#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────
# ingress-inventory.sh
# Step 1 of an ingress-nginx → Traefik migration: list every Ingress, its class
# and its nginx.ingress.kubernetes.io/* annotations, and flag the annotations
# Traefik's ingress-nginx provider does not support.
#
#   scripts/ingress-inventory.sh            # current kube context
#   KUBECONFIG=... scripts/ingress-inventory.sh
#
# Exit code 0: nothing blocking. Exit code 2: unsupported annotations found.
#
# The unsupported list comes from Traefik v3.8's documentation
# ("Traefik & Ingresses with NGINX Annotations" → Limitations → Unsupported
# Annotations). Re-check it when you upgrade Traefik:
# https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/ingress-nginx/
# ─────────────────────────────────────────────────────────────
set -euo pipefail

UNSUPPORTED=(
  auth-tls-error-page auth-tls-match-cn
  auth-cache-key auth-cache-duration
  auth-keepalive auth-keepalive-share-vars auth-keepalive-requests auth-keepalive-timeout
  auth-proxy-set-headers auth-always-set-cookie auth-request-redirect auth-signin-redirect-param
  disable-proxy-intercept-errors
  limit-rate-after limit-rate
  global-rate-limit global-rate-limit-window global-rate-limit-key global-rate-limit-ignored-cidrs
  preserve-trailing-slash
  proxy-cookie-domain proxy-cookie-path proxy-busy-buffers-size
  proxy-redirect-from proxy-redirect-to
  proxy-ssl-ciphers proxy-ssl-verify-depth proxy-ssl-protocols
  enable-rewrite-log satisfy
  session-cookie-conditional-samesite-none session-cookie-change-on-failure
  upstream-hash-by-subset upstream-hash-by-subset-size
  ssl-ciphers ssl-prefer-server-ciphers http2-push-preload connection-proxy-header
  enable-opentracing opentracing-trust-incoming-span
  enable-opentelemetry opentelemetry-trust-incoming-span
  enable-modsecurity enable-owasp-core-rules modsecurity-transaction-id modsecurity-snippet
  mirror-request-body mirror-target mirror-host
  denylist-source-range stream-snippet
)

# Supported, but behave differently enough that they need a test (same source)
REVIEW=(
  auth-url auth-snippet configuration-snippet server-snippet
  ssl-passthrough affinity affinity-mode affinity-canary-behavior
  backend-protocol proxy-http-version proxy-next-upstream
  enable-cors cors-allow-origin limit-rps limit-rpm limit-connections
  use-regex rewrite-target custom-headers
)

in_list() {
  local needle="$1"; shift
  local item
  for item in "$@"; do [[ "$item" == "$needle" ]] && return 0; done
  return 1
}

PREFIX="nginx.ingress.kubernetes.io/"

# namespace/name <TAB> class <TAB> annotation keys (space separated)
TEMPLATE='{{range .items}}{{.metadata.namespace}}/{{.metadata.name}}{{"\t"}}{{if .spec.ingressClassName}}{{.spec.ingressClassName}}{{else}}<none>{{end}}{{"\t"}}{{range $k, $v := .metadata.annotations}}{{$k}} {{end}}{{"\n"}}{{end}}'

ROWS="$(kubectl get ingress --all-namespaces -o go-template="$TEMPLATE")"

if [[ -z "$ROWS" ]]; then
  echo "No Ingress objects found."
  exit 0
fi

blocking=0
total=0
printf "%-40s %-10s %s\n" "INGRESS" "CLASS" "NGINX ANNOTATIONS"
while IFS=$'\t' read -r name class keys; do
  total=$((total + 1))
  notes=()
  for key in $keys; do
    [[ "$key" == "$PREFIX"* ]] || continue
    short="${key#"$PREFIX"}"
    if in_list "$short" "${UNSUPPORTED[@]}"; then
      notes+=("$short[UNSUPPORTED]")
      blocking=$((blocking + 1))
    elif in_list "$short" "${REVIEW[@]}"; then
      notes+=("$short[review]")
    else
      notes+=("$short")
    fi
  done
  printf "%-40s %-10s %s\n" "$name" "$class" "${notes[*]:-—}"
done <<<"$ROWS"

echo
echo "Ingresses: $total   Unsupported annotations: $blocking"
echo "[UNSUPPORTED] needs a redesign before cutover (Traefik middleware, app change or drop)."
echo "[review]      is supported but behaves differently; cover it with a test."

[[ "$blocking" -eq 0 ]] || exit 2
