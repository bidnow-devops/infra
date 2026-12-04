#!/usr/bin/env bash
set -euo pipefail

ENVIRONMENT="${1:?usage: platform-install.sh <nonprod|prod>}"
case "$ENVIRONMENT" in nonprod|prod) ;; *) echo "unknown environment: $ENVIRONMENT" >&2; exit 1 ;; esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="$ROOT/platform"
# shellcheck source=/dev/null
source "$PLATFORM/versions.env"

# shellcheck source=/dev/null
source "$ROOT/config.env"   # PROJECT, AWS_REGION, DOMAIN
CLUSTER_NAME="${PROJECT}-${ENVIRONMENT}"
export AWS_REGION ENVIRONMENT CLUSTER_NAME

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

log "Connecting to $CLUSTER_NAME"
aws eks update-kubeconfig --name "$CLUSTER_NAME" --region "$AWS_REGION" >/dev/null
VPC_ID="$(aws eks describe-cluster --name "$CLUSTER_NAME" --region "$AWS_REGION" \
  --query 'cluster.resourcesVpcConfig.vpcId' --output text)"
kubectl get nodes -o wide

log "Step 1-2: base manifests (storage class, namespaces, RBAC, quotas, network policies)"
kubectl apply -f "$PLATFORM/manifests/common/pre/"
kubectl apply -f "$PLATFORM/manifests/$ENVIRONMENT/"

log "Helm repositories"
helm repo add eks https://aws.github.io/eks-charts --force-update >/dev/null
helm repo add external-secrets https://charts.external-secrets.io --force-update >/dev/null
helm repo add external-dns https://kubernetes-sigs.github.io/external-dns/ --force-update >/dev/null
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update >/dev/null
helm repo add grafana https://grafana.github.io/helm-charts --force-update >/dev/null
helm repo update >/dev/null

helm_install() {
  local release="$1" chart="$2" version="$3" namespace="$4"; shift 4
  local args=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do
    [[ -f "$1" ]] && args+=(-f "$1")
    shift
  done
  [[ "${1:-}" == "--" ]] && shift
  log "helm upgrade --install $release ($chart $version) in $namespace"
  helm upgrade --install "$release" "$chart" \
    --version "$version" \
    --namespace "$namespace" --create-namespace \
    "${args[@]}" "$@" \
    --atomic --wait --timeout 10m
}

log "Step 3: controllers"
helm_install aws-load-balancer-controller eks/aws-load-balancer-controller "$LBC_CHART_VERSION" kube-system \
  "$PLATFORM/aws-load-balancer-controller/values.yaml" \
  "$PLATFORM/aws-load-balancer-controller/values-$ENVIRONMENT.yaml" \
  -- --set clusterName="$CLUSTER_NAME" --set region="$AWS_REGION" --set vpcId="$VPC_ID"

helm_install external-secrets external-secrets/external-secrets "$EXTERNAL_SECRETS_CHART_VERSION" external-secrets \
  "$PLATFORM/external-secrets/values.yaml"

if [[ -n "${DOMAIN:-}" ]]; then
  helm_install external-dns external-dns/external-dns "$EXTERNAL_DNS_CHART_VERSION" external-dns \
    "$PLATFORM/external-dns/values.yaml" \
    "$PLATFORM/external-dns/values-$ENVIRONMENT.yaml" \
    -- --set "domainFilters[0]=$DOMAIN"
else
  log "No DOMAIN in config.env: skipping ExternalDNS (no-domain mode, apps use the ALB hostname)"
fi

log "Step 4: secret store + Grafana admin secret"
kubectl wait --for=condition=Established crd/clustersecretstores.external-secrets.io --timeout=120s
for f in "$PLATFORM"/manifests/common/post/*.yaml; do
  # shellcheck disable=SC2016
  envsubst '${AWS_REGION} ${ENVIRONMENT}' < "$f" | kubectl apply -f -
done
if ! kubectl -n monitoring wait --for=condition=Ready externalsecret/grafana-admin --timeout=120s; then
  echo "ERROR: Grafana admin secret not synced. Did you create ${ENVIRONMENT}/monitoring/grafana-admin in Secrets Manager? (README step 5)" >&2
  kubectl -n monitoring describe externalsecret grafana-admin >&2
  exit 1
fi

log "Step 5: monitoring"
helm_install kube-prometheus-stack prometheus-community/kube-prometheus-stack "$KUBE_PROMETHEUS_STACK_CHART_VERSION" monitoring \
  "$PLATFORM/monitoring/kube-prometheus-stack.yaml" \
  "$PLATFORM/monitoring/kube-prometheus-stack-$ENVIRONMENT.yaml"

helm_install loki grafana/loki "$LOKI_CHART_VERSION" monitoring \
  "$PLATFORM/monitoring/loki.yaml" \
  "$PLATFORM/monitoring/loki-$ENVIRONMENT.yaml"

helm_install alloy grafana/alloy "$ALLOY_CHART_VERSION" monitoring \
  "$PLATFORM/monitoring/alloy.yaml" \
  "$PLATFORM/monitoring/alloy-$ENVIRONMENT.yaml"

log "Done. Add-ons in $CLUSTER_NAME:"
helm list -A
