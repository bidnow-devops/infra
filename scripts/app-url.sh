#!/usr/bin/env bash
# Print the public URL of an environment (stdout = the URL only).
#   usage: app-url.sh <dev|staging|prod> [component]
# Frontend and backend share the address: the backend is under /api.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "$ROOT/scripts/lib.sh"
url_of "${1:?usage: app-url.sh <dev|staging|prod> [component]}"
