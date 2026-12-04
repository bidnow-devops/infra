#!/usr/bin/env bash
# Deploy one component into one namespace of this server, with the namespace-limited identity.
#   usage: deploy.sh <frontend|backend> <dev|staging|prod> <sha256:digest> [release]
set -euo pipefail
# shellcheck source=scripts/host/common.sh
source "$(dirname "$0")/common.sh"

COMPONENT="${1:?usage: deploy.sh <component> <namespace> <digest> [release]}"
NAMESPACE="${2:?namespace required}"
DIGEST="${3:?digest required}"
RELEASE="${4:-}"
[[ "$COMPONENT" =~ ^(frontend|backend)$ ]] || { echo "component must be frontend or backend" >&2; exit 1; }
[[ "$NAMESPACE" =~ ^(dev|staging|prod)$ ]]  || { echo "namespace must be dev, staging or prod" >&2; exit 1; }
[[ "$DIGEST" =~ ^sha256:[a-f0-9]{64}$ ]]     || { echo "bad digest: $DIGEST" >&2; exit 1; }
VALUES="$ROOT/helm/values/$NAMESPACE/$COMPONENT.yaml"
kubectl get namespace "$NAMESPACE" >/dev/null 2>&1 \
  || { echo "namespace $NAMESPACE doesn't exist on this server: run the platform workflow first" >&2; exit 1; }

ACCOUNT="$(aws sts get-caller-identity --region "$AWS_REGION" --query Account --output text)"
REPOSITORY="$ACCOUNT.dkr.ecr.$AWS_REGION.amazonaws.com/$PROJECT-$COMPONENT"
HOST="$(host_of "$NAMESPACE")"

/usr/local/bin/ecr-pull-secret >/dev/null   # fresh pull token before pulling a new image
use_deployer_identity "$NAMESPACE"

echo "==> $COMPONENT @ $DIGEST -> $NAMESPACE (release: ${RELEASE:-none}, host: $HOST)"
helm upgrade --install "$COMPONENT" "$ROOT/helm/charts/service" \
  --namespace "$NAMESPACE" -f "$VALUES" \
  --set image.repository="$REPOSITORY" --set image.digest="$DIGEST" \
  --set-string release="$RELEASE" --set-string ingress.host="$HOST" \
  --atomic --wait --timeout 5m --history-max 10
kubectl -n "$NAMESPACE" rollout status "deploy/$COMPONENT" --timeout=60s
echo "==> $COMPONENT deployed: http://$HOST"
