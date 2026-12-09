#!/usr/bin/env bash
# Print what a component runs now on this server (empty if never deployed). Used before prod
# deploys, so a failed deploy can be rolled back by re-deploying the same image everywhere:
# Helm revision numbers differ between servers, image digests don't.
#   usage: history.sh <namespace> <component>
#   output: REVISION=<helm revision>  DIGEST=<sha256:...>  RELEASE=<release name>  (one per line)
set -euo pipefail
# shellcheck source=scripts/host/common.sh
source "$(dirname "$0")/common.sh"
NAMESPACE="${1:?usage: history.sh <namespace> <component>}"; COMPONENT="${2:?component required}"
[[ "$NAMESPACE" =~ ^(dev|staging|prod)$ && "$COMPONENT" =~ ^(frontend|backend)$ ]] || { echo "bad arguments" >&2; exit 1; }
use_deployer_identity "$NAMESPACE"
rev="$(helm history "$COMPONENT" -n "$NAMESPACE" --max 1 -o json 2>/dev/null | sed -n 's/.*"revision":\([0-9]*\).*/\1/p' | tail -1)"
image="$(kubectl -n "$NAMESPACE" get deploy "$COMPONENT" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)"
release="$(kubectl -n "$NAMESPACE" get deploy "$COMPONENT" -o jsonpath='{.metadata.labels.app\.kubernetes\.io/version}' 2>/dev/null || true)"
digest=""
[[ "$image" == *@sha256:* ]] && digest="${image##*@}"
echo "REVISION=${rev}"
echo "DIGEST=${digest}"
echo "RELEASE=${release}"
