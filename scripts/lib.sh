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

# Print "<instance id> <public ip> <public host>" for every running k3s server of a stage, one per
# line (prod has several behind a load balancer). <public host> is the load balancer's address,
# or "None" when the stage is served straight from its server.
servers_of() {
  local stage="$1" out
  out="$(aws ec2 describe-instances --region "$AWS_REGION" \
    --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Environment,Values=$stage" \
              "Name=tag:Role,Values=k3s" "Name=instance-state-name,Values=running" \
    --query "Reservations[].Instances[].[InstanceId,PublicIpAddress,Tags[?Key=='PublicHost']|[0].Value]" \
    --output text | sort)"
  [[ -n "$out" ]] || { echo "no running k3s server for stage '$stage'" >&2; return 1; }
  echo "$out"
}

# The first server of a stage: "<instance id> <public ip>" (for a shell; deploys use servers_of).
server_of() {
  servers_of "$1" | head -1 | awk '{print $1 "\t" $2}'
}

# Public URL of a namespace (same address for frontend and backend: /api goes to the backend).
url_of() {
  local ns="$1" id ip host
  if [[ -n "${DOMAIN:-}" ]]; then
    [[ "$ns" == prod ]] && echo "http://$DOMAIN" || echo "http://$ns.$DOMAIN"
    return
  fi
  read -r id ip host < <(servers_of "$(stage_of "$ns")" | head -1)
  : "$id"
  if [[ -n "$host" && "$host" != None ]]; then
    echo "http://$host"          # load balancer in front of the stage's servers
  else
    echo "http://$ns.${ip//./-}.sslip.io"
  fi
}
