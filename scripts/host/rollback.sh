#!/usr/bin/env bash
# Roll a component back to a Helm revision.
#   usage: rollback.sh <namespace> <component> <revision>
set -euo pipefail
# shellcheck source=scripts/host/common.sh
source "$(dirname "$0")/common.sh"
NAMESPACE="${1:?usage: rollback.sh <namespace> <component> <revision>}"; COMPONENT="${2:?}"; REVISION="${3:?}"
[[ "$NAMESPACE" =~ ^(dev|staging|prod)$ && "$COMPONENT" =~ ^(frontend|backend)$ && "$REVISION" =~ ^[0-9]+$ ]] \
  || { echo "bad arguments" >&2; exit 1; }
use_deployer_identity "$NAMESPACE"
helm rollback "$COMPONENT" "$REVISION" -n "$NAMESPACE" --wait --timeout 5m
echo "==> $COMPONENT in $NAMESPACE rolled back to revision $REVISION"
