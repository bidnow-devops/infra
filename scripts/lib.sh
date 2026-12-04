#!/usr/bin/env bash
# Shared helpers for the scripts that run on a laptop or a GitHub runner (not on the servers).
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/config.env"   # PROJECT, AWS_REGION, DOMAIN

# nonprod server runs dev + staging; prod server runs prod.
stage_of() {
  case "$1" in
    dev|staging) echo nonprod ;;
    prod) echo prod ;;
    *) echo "unknown namespace '$1' (dev, staging or prod)" >&2; return 1 ;;
  esac
}

# Print "<instance id> <public ip>" of the running k3s server of a stage.
server_of() {
  local stage="$1" out
  out="$(aws ec2 describe-instances --region "$AWS_REGION" \
    --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Environment,Values=$stage" \
              "Name=tag:Role,Values=k3s" "Name=instance-state-name,Values=running" \
    --query 'Reservations[].Instances[].[InstanceId,PublicIpAddress]' --output text)"
  [[ -n "$out" && "$(wc -l <<<"$out")" -eq 1 ]] \
    || { echo "expected exactly one running k3s server for stage '$stage', found: '${out:-none}'" >&2; return 1; }
  echo "$out"
}

# Public URL of a namespace (same address for frontend and backend: /api goes to the backend).
url_of() {
  local ns="$1" ip
  if [[ -n "${DOMAIN:-}" ]]; then
    [[ "$ns" == prod ]] && echo "http://$DOMAIN" || echo "http://$ns.$DOMAIN"
    return
  fi
  ip="$(server_of "$(stage_of "$ns")" | awk '{print $2}')"
  echo "http://$ns.${ip//./-}.sslip.io"
}
