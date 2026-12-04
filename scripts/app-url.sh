#!/usr/bin/env bash
# Print the public URL of a deployed component (stdout = the URL only; progress goes to stderr).
#
#   usage: app-url.sh <namespace> <component>
#
# DOMAIN set (config.env)  -> https://<ingress.host from helm/values/<namespace>/<component>.yaml>
# DOMAIN empty             -> waits for the load balancer, prints http://<ALB hostname> from the
#                             Ingress status. Uses the current kubectl context (deploy.sh and the
#                             workflows set it with `aws eks update-kubeconfig`).
#
# APP_URL_TIMEOUT: seconds to wait for the load balancer (default 300; 0 = check once, don't wait).
set -euo pipefail

NAMESPACE="${1:?usage: app-url.sh <namespace> <component>}"
COMPONENT="${2:?component required}"
TIMEOUT="${APP_URL_TIMEOUT:-300}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/config.env"

[[ "$COMPONENT" =~ ^(frontend|backend)$ ]] || { echo "component must be frontend or backend" >&2; exit 1; }

if [[ -n "${DOMAIN:-}" ]]; then
  VALUES="$ROOT/helm/values/$NAMESPACE/$COMPONENT.yaml"
  [[ -f "$VALUES" ]] || { echo "no values file $VALUES" >&2; exit 1; }
  host="$(yq -r '.ingress.host // ""' "$VALUES")"
  [[ -n "$host" ]] || { echo "ingress.host is empty in $VALUES" >&2; exit 1; }
  echo "https://$host"
  exit 0
fi

deadline=$((SECONDS + TIMEOUT))
while :; do
  host="$(kubectl -n "$NAMESPACE" get ingress "$COMPONENT" \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  if [[ -n "$host" ]]; then
    echo "http://$host"
    exit 0
  fi
  if ((SECONDS >= deadline)); then
    echo "no load balancer hostname on ingress $NAMESPACE/$COMPONENT (waited ${TIMEOUT}s)" >&2
    exit 1
  fi
  echo "waiting for the load balancer of $NAMESPACE/$COMPONENT ..." >&2
  sleep 10
done
