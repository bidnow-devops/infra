#!/usr/bin/env bash
# Create or update the app namespaces (Pod Security, quotas, default-deny networking, deploy RBAC)
# on a stage's k3s server.   usage: platform-install.sh <nonprod|prod>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="${1:?usage: platform-install.sh <nonprod|prod>}"
"$ROOT/scripts/remote.sh" "$STAGE" scripts/host/platform.sh "$STAGE"
