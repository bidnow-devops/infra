#!/usr/bin/env bash
# Set up this server's app namespaces: Pod Security, quotas, default-deny network policies, RBAC.
#   usage: platform.sh <nonprod|prod>     (run through scripts/remote.sh; safe to re-run)
set -euo pipefail
# shellcheck source=scripts/host/common.sh
source "$(dirname "$0")/common.sh"

STAGE="${1:?usage: platform.sh <nonprod|prod>}"
[[ "$STAGE" =~ ^(nonprod|prod)$ ]] || { echo "stage must be nonprod or prod" >&2; exit 1; }

kubectl apply -f "$ROOT/platform/manifests/common/"
kubectl apply -f "$ROOT/platform/manifests/$STAGE/"
/usr/local/bin/ecr-pull-secret      # pull credentials into the (new) namespaces right away

echo
kubectl get nodes -o wide
kubectl get namespaces -l environment -L pod-security.kubernetes.io/enforce
for ns in $(kubectl get namespaces -l environment -o jsonpath='{.items[*].metadata.name}'); do
  echo "$ns -> http://$(host_of "$ns")"
done
