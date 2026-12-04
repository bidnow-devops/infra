#!/usr/bin/env bash
# Print the current Helm revision of a component (empty if never deployed). Used before prod deploys.
#   usage: history.sh <namespace> <component>
set -euo pipefail
# shellcheck source=scripts/host/common.sh
source "$(dirname "$0")/common.sh"
NAMESPACE="${1:?usage: history.sh <namespace> <component>}"; COMPONENT="${2:?component required}"
[[ "$NAMESPACE" =~ ^(dev|staging|prod)$ && "$COMPONENT" =~ ^(frontend|backend)$ ]] || { echo "bad arguments" >&2; exit 1; }
use_deployer_identity "$NAMESPACE"
rev="$(helm history "$COMPONENT" -n "$NAMESPACE" --max 1 -o json 2>/dev/null | sed -n 's/.*"revision":\([0-9]*\).*/\1/p' | tail -1)"
echo "REVISION=${rev}"
