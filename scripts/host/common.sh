#!/usr/bin/env bash
# Sourced by scripts/host/*.sh. These run ON a k3s server, as root, started by remote.sh (SSM).
export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml   # admin: used only to set up namespaces and short tokens
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/config.env"   # PROJECT, AWS_REGION, DOMAIN

[[ -f /var/lib/k3s-bootstrap-done ]] || {
  echo "k3s isn't installed yet: first boot still running? See /var/log/k3s-bootstrap.log" >&2
  exit 1
}

imds() {
  local token
  token="$(curl -fsS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')"
  curl -fsS -H "X-aws-ec2-metadata-token: $token" "http://169.254.169.254/latest/meta-data/$1"
}

# Public host name of a namespace on this server: the domain, else the load balancer in front of
# this stage (instance tag PublicHost, set by Terraform), else <ns>.<this server's ip>.sslip.io.
host_of() {
  local ns="$1" ip lb
  if [[ -n "${DOMAIN:-}" ]]; then
    [[ "$ns" == prod ]] && echo "$DOMAIN" || echo "$ns.$DOMAIN"
    return
  fi
  if lb="$(imds tags/instance/PublicHost 2>/dev/null)" && [[ -n "$lb" ]]; then
    echo "$lb"
    return
  fi
  ip="$(imds public-ipv4)"
  echo "$ns.${ip//./-}.sslip.io"
}

# Run the rest of the script as the namespace's "deployer" ServiceAccount (ClusterRole app-deployer):
# a 15-minute token, no access to Secrets, nothing outside the namespace.
use_deployer_identity() {
  local ns="$1" token
  token="$(kubectl -n "$ns" create token deployer --duration=15m)"
  DEPLOYER_KUBECONFIG="$(mktemp)"
  chmod 600 "$DEPLOYER_KUBECONFIG"
  kubectl config --kubeconfig "$DEPLOYER_KUBECONFIG" set-cluster k3s --server https://127.0.0.1:6443 \
    --certificate-authority /var/lib/rancher/k3s/server/tls/server-ca.crt --embed-certs >/dev/null
  kubectl config --kubeconfig "$DEPLOYER_KUBECONFIG" set-credentials deployer --token "$token" >/dev/null
  kubectl config --kubeconfig "$DEPLOYER_KUBECONFIG" set-context deploy --cluster k3s --user deployer --namespace "$ns" >/dev/null
  kubectl config --kubeconfig "$DEPLOYER_KUBECONFIG" use-context deploy >/dev/null
  export KUBECONFIG="$DEPLOYER_KUBECONFIG" HELM_DRIVER=configmap
  trap 'rm -f "$DEPLOYER_KUBECONFIG"' EXIT
}
