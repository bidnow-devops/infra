#!/usr/bin/env bash
set -euo pipefail

# 40 attempts x ~6s = ~4 minutes: enough for a brand-new ALB (no-domain mode) to start answering.
FRONTEND="" API="" CONTRACT="" ATTEMPTS="${SMOKE_ATTEMPTS:-40}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --frontend) FRONTEND="$2"; shift 2 ;;
    --api) API="$2"; shift 2 ;;
    --contract) CONTRACT="$2"; shift 2 ;;
    *) echo "unknown arg $1" >&2; exit 1 ;;
  esac
done

check() {
  local name="$1" url="$2" i
  for ((i = 1; i <= ATTEMPTS; i++)); do
    if curl -fsS --max-time 5 -o /dev/null "$url"; then
      echo "PASS  $name  $url"
      return 0
    fi
    sleep 6
  done
  echo "FAIL  $name  $url (after $ATTEMPTS attempts)" >&2
  return 1
}

failed=0
if [[ -n "$FRONTEND" ]]; then
  check "frontend home" "$FRONTEND/" || failed=1
fi

if [[ -n "$API" ]]; then
  check "api liveness"  "$API/api/healthz" || failed=1
  check "api readiness (DB reachable)" "$API/api/readyz" || failed=1

  if [[ -n "$CONTRACT" ]]; then
    served="$(curl -fsS --max-time 5 "$API/api/version" | jq -r '.api_contract_version // empty' || true)"
    if [[ "$served" == "$CONTRACT" ]]; then
      echo "PASS  api contract  $served"
    else
      echo "FAIL  api contract  expected '$CONTRACT', backend serves '${served:-unknown}'" >&2
      failed=1
    fi
  fi
fi

exit "$failed"
