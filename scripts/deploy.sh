#!/usr/bin/env bash
set -euo pipefail

COMPONENT="${1:?usage: deploy.sh <component> <namespace> <digest> [release]}"
NAMESPACE="${2:?namespace required}"
DIGEST="${3:?digest required}"
RELEASE="${4:-}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/config.env"   # PROJECT, AWS_REGION, DOMAIN
VALUES="$ROOT/helm/values/$NAMESPACE/$COMPONENT.yaml"

[[ "$COMPONENT" =~ ^(frontend|backend)$ ]] || { echo "component must be frontend or backend" >&2; exit 1; }
[[ "$DIGEST" =~ ^sha256:[a-f0-9]{64}$ ]]   || { echo "digest must look like sha256:<64 hex chars>, got: $DIGEST" >&2; exit 1; }
[[ -f "$VALUES" ]] || { echo "no values file $VALUES (is $COMPONENT meant to run in $NAMESPACE?)" >&2; exit 1; }

if [[ "$NAMESPACE" == "prod" ]]; then CLUSTER="$PROJECT-prod"; else CLUSTER="$PROJECT-nonprod"; fi

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
REPOSITORY="$ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com/$PROJECT-$COMPONENT"

echo "==> $COMPONENT @ $DIGEST -> $CLUSTER/$NAMESPACE (release: ${RELEASE:-none})"

aws ecr describe-images --region "$AWS_REGION" --repository-name "$PROJECT-$COMPONENT" \
  --image-ids imageDigest="$DIGEST" >/dev/null \
  || { echo "image $PROJECT-$COMPONENT@$DIGEST not found in ECR" >&2; exit 1; }

aws eks update-kubeconfig --name "$CLUSTER" --region "$AWS_REGION" >/dev/null

EXTRA=()
if [[ "$COMPONENT" == "backend" ]]; then
  DB_ID="$PROJECT-$NAMESPACE"
  read -r DB_HOST DB_PORT DB_SECRET_ARN < <(aws rds describe-db-instances --region "$AWS_REGION" \
    --db-instance-identifier "$DB_ID" \
    --query 'DBInstances[0].[Endpoint.Address, Endpoint.Port, MasterUserSecret.SecretArn]' \
    --output text)
  [[ -n "${DB_HOST:-}" && "$DB_HOST" != "None" && -n "${DB_SECRET_ARN:-}" && "$DB_SECRET_ARN" != "None" ]] \
    || { echo "could not read endpoint/secret of RDS instance $DB_ID" >&2; exit 1; }
  echo "    database: $DB_ID ($DB_HOST:$DB_PORT)"
  EXTRA+=(--set db.host="$DB_HOST" --set db.port="$DB_PORT" --set db.secretArn="$DB_SECRET_ARN")
fi

# No-domain mode: plain HTTP on the load balancer's AWS hostname (one ALB per namespace).
# fe-dev and be-dev are then different origins, so wire them to each other's ALB address.
if [[ -z "${DOMAIN:-}" ]]; then
  echo "    no DOMAIN set: HTTP only, served on the load balancer hostname"
  EXTRA+=(--set-string ingress.host=)
  if [[ "$COMPONENT" == "frontend" && "$NAMESPACE" == "fe-dev" ]]; then
    if BE_URL="$(APP_URL_TIMEOUT=0 "$ROOT/scripts/app-url.sh" be-dev backend 2>/dev/null)"; then
      echo "    API_BASE_URL: $BE_URL/api"
      EXTRA+=(--set-string env.API_BASE_URL="$BE_URL/api")
    else
      echo "WARNING: be-dev backend has no load balancer yet, so API_BASE_URL keeps its default from $VALUES." >&2
      echo "         Deploy the backend to be-dev, then redeploy the frontend." >&2
    fi
  fi
  if [[ "$COMPONENT" == "backend" && "$NAMESPACE" == "be-dev" ]]; then
    FE_URL="$(APP_URL_TIMEOUT=0 "$ROOT/scripts/app-url.sh" fe-dev frontend 2>/dev/null || true)"
    echo "    CORS_ALLOWED_ORIGINS: ${FE_URL:-*}"
    EXTRA+=(--set-string env.CORS_ALLOWED_ORIGINS="${FE_URL:-*}")
  fi
fi

export HELM_DRIVER=configmap
helm upgrade --install "$COMPONENT" "$ROOT/helm/charts/service" \
  --namespace "$NAMESPACE" \
  -f "$VALUES" \
  --set image.repository="$REPOSITORY" \
  --set image.digest="$DIGEST" \
  --set-string release="$RELEASE" \
  "${EXTRA[@]}" \
  --atomic --wait --timeout 10m \
  --history-max 10

kubectl -n "$NAMESPACE" rollout status "deploy/$COMPONENT" --timeout=60s
echo "==> $COMPONENT deployed to $NAMESPACE"
if URL="$("$ROOT/scripts/app-url.sh" "$NAMESPACE" "$COMPONENT")"; then
  echo "==> URL: $URL"
else
  echo "WARNING: could not determine the URL yet; run scripts/app-url.sh $NAMESPACE $COMPONENT later." >&2
fi
