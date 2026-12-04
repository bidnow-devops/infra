#!/usr/bin/env bash
# Deploy one component (by immutable image digest) to dev, staging or prod.
#   usage: deploy.sh <frontend|backend> <dev|staging|prod> <sha256:digest> [release]
# Checks the image exists in ECR, then runs scripts/host/deploy.sh on the right server via SSM.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "$ROOT/scripts/lib.sh"

COMPONENT="${1:?usage: deploy.sh <component> <namespace> <digest> [release]}"
NAMESPACE="${2:?namespace required}"
DIGEST="${3:?digest required}"
RELEASE="${4:-}"
[[ "$COMPONENT" =~ ^(frontend|backend)$ ]] || { echo "component must be frontend or backend" >&2; exit 1; }
[[ "$DIGEST" =~ ^sha256:[a-f0-9]{64}$ ]]   || { echo "digest must look like sha256:<64 hex chars>, got: $DIGEST" >&2; exit 1; }
[[ -z "$RELEASE" || "$RELEASE" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,100}$ ]] || { echo "bad release name: $RELEASE" >&2; exit 1; }
[[ -f "$ROOT/helm/values/$NAMESPACE/$COMPONENT.yaml" ]] || { echo "no values file for $COMPONENT in $NAMESPACE" >&2; exit 1; }
STAGE="$(stage_of "$NAMESPACE")"

aws ecr describe-images --region "$AWS_REGION" --repository-name "$PROJECT-$COMPONENT" \
  --image-ids imageDigest="$DIGEST" >/dev/null \
  || { echo "image $PROJECT-$COMPONENT@$DIGEST not found in ECR" >&2; exit 1; }

"$ROOT/scripts/remote.sh" "$STAGE" scripts/host/deploy.sh "$COMPONENT" "$NAMESPACE" "$DIGEST" ${RELEASE:+"$RELEASE"}
