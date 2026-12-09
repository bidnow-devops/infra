#!/usr/bin/env bash
# Set up this server's app namespaces: Pod Security, quotas, default-deny network policies, RBAC.
#   usage: platform.sh <nonprod|prod>     (run through scripts/remote.sh; safe to re-run)
set -euo pipefail
# shellcheck source=scripts/host/common.sh
source "$(dirname "$0")/common.sh"

STAGE="${1:?usage: platform.sh <nonprod|prod>}"
[[ "$STAGE" =~ ^(nonprod|prod)$ ]] || { echo "stage must be nonprod or prod" >&2; exit 1; }

kubectl apply -f "$ROOT/platform/manifests/common/"
kubectl apply -f "$ROOT/platform/manifests/$STAGE/"
/usr/local/bin/ecr-pull-secret      # pull credentials into the (new) namespaces right away

# Database settings for the backend: Secret "db" in each app namespace (host, port, database,
# user, password, and ca.pem for TLS), mounted by the backend pods. Refreshed every 15 minutes.
#   - Stage with RDS (prod; instance tags DbHost + DbSecretArn from Terraform): address and
#     password of the shared RDS database, plus the RDS CA bundle for verified TLS.
#   - Otherwise (nonprod): the namespace's own Postgres pod (platform/manifests/nonprod/postgres.yaml),
#     with a random password made once and kept.
{
  echo '#!/bin/bash'
  echo "AWS_REGION='$AWS_REGION'"
  cat <<'SCRIPT'
# Writes Secret "db" into every app namespace. Installed by scripts/host/platform.sh; run by
# db-credentials.timer.
set -euo pipefail
export PATH=/usr/local/bin:/usr/bin:/bin KUBECONFIG=/etc/rancher/k3s/k3s.yaml
umask 077
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

tag() {   # value of this server's instance tag $1, or nothing
  local token
  token="$(curl -fsS -X PUT http://169.254.169.254/latest/api/token \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null)" || return 0
  curl -fsS -H "X-aws-ec2-metadata-token: $token" \
    "http://169.254.169.254/latest/meta-data/tags/instance/$1" 2>/dev/null || true
}

write_secret() {   # <namespace> <dir with one file per key>
  kubectl -n "$1" create secret generic db --from-file="$2" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "db settings written in $1"
}

db_host="$(tag DbHost)"
db_secret="$(tag DbSecretArn)"
namespaces="$(kubectl get namespaces -l environment -o jsonpath='{.items[*].metadata.name}')"

if [[ -n "$db_host" && -n "$db_secret" ]]; then
  mkdir -p "$tmp/db"
  aws secretsmanager get-secret-value --region "$AWS_REGION" --secret-id "$db_secret" \
    --query SecretString --output text > "$tmp/db/password"
  # CA bundle for this region's RDS certificates (kept from the last run if the download fails).
  if curl -fsS --max-time 20 "https://truststore.pki.rds.amazonaws.com/$AWS_REGION/$AWS_REGION-bundle.pem" \
       -o /etc/rds-ca.pem.new; then
    mv /etc/rds-ca.pem.new /etc/rds-ca.pem
  else
    rm -f /etc/rds-ca.pem.new
  fi
  [[ -s /etc/rds-ca.pem ]] || { echo "no RDS CA bundle yet" >&2; exit 1; }
  cp /etc/rds-ca.pem "$tmp/db/ca.pem"
  printf '%s' "$db_host" > "$tmp/db/host"
  printf '5432' > "$tmp/db/port"
  printf 'orders' > "$tmp/db/database"
  printf 'app' > "$tmp/db/user"
  for ns in $namespaces; do write_secret "$ns" "$tmp/db"; done
else
  for ns in $namespaces; do
    # Only namespaces that run their own Postgres pod (nonprod). On a stage whose RDS tags aren't
    # there yet (terraform still applying), write nothing and wait for the next run.
    kubectl -n "$ns" get statefulset postgres >/dev/null 2>&1 || { echo "no database for $ns yet" >&2; continue; }
    kubectl -n "$ns" get secret db >/dev/null 2>&1 && continue   # keep the existing password
    mkdir -p "$tmp/$ns"
    openssl rand -hex 24 | tr -d '\n' > "$tmp/$ns/password"
    printf 'postgres' > "$tmp/$ns/host"
    printf '5432' > "$tmp/$ns/port"
    printf 'orders' > "$tmp/$ns/database"
    printf 'app' > "$tmp/$ns/user"
    write_secret "$ns" "$tmp/$ns"
  done
fi
SCRIPT
} > /usr/local/bin/db-credentials
chmod 0700 /usr/local/bin/db-credentials

cat > /etc/systemd/system/db-credentials.service <<'UNIT'
[Unit]
Description=Write the database settings (Secret db) into the app namespaces
After=k3s.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/db-credentials
UNIT
cat > /etc/systemd/system/db-credentials.timer <<'UNIT'
[Unit]
Description=Refresh the database settings every 15 minutes
[Timer]
OnBootSec=1min
OnUnitActiveSec=15min
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now db-credentials.timer
# Right away, so the Postgres pods and a deploy can follow. If the database doesn't exist yet
# (terraform still applying), the timer keeps retrying every 15 minutes on its own.
/usr/local/bin/db-credentials \
  || echo "WARNING: database settings not written yet; retried every 15 min (systemctl status db-credentials)" >&2

echo
kubectl get nodes -o wide
kubectl get namespaces -l environment -L pod-security.kubernetes.io/enforce
for ns in $(kubectl get namespaces -l environment -o jsonpath='{.items[*].metadata.name}'); do
  echo "$ns -> http://$(host_of "$ns")"
done
