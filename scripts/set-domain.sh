#!/usr/bin/env bash
# Switch from no-domain mode to a real domain (or change the domain).
#
#   usage: set-domain.sh <your-domain>      e.g. set-domain.sh mycompany.com
#
# 1. sets DOMAIN in config.env
# 2. sets `domain` in terraform/global and terraform/environments/* terraform.tfvars
# 3. replaces the placeholder example.com (or the previously set DOMAIN) everywhere else
set -euo pipefail

NEW="${1:?usage: set-domain.sh <your-domain>}"
NEW="$(tr '[:upper:]' '[:lower:]' <<<"$NEW")"
NEW="${NEW%.}"

LABEL='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
[[ "$NEW" =~ ^($LABEL\.)+[a-z]{2,63}$ && ${#NEW} -le 253 ]] \
  || { echo "not a valid domain name: '$1' (expected something like mycompany.com)" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=/dev/null
source config.env

OLD="${DOMAIN:-example.com}"
[[ "$OLD" != "$NEW" ]] || { echo "DOMAIN is already $NEW"; exit 0; }

sed -i.bak -E "s/^DOMAIN=.*/DOMAIN=${NEW}/" config.env && rm -f config.env.bak
echo "updated config.env (DOMAIN=$NEW)"

for f in terraform/global/terraform.tfvars terraform/environments/*/terraform.tfvars; do
  sed -i.bak -E "s/^(domain[[:space:]]*=[[:space:]]*).*/\1\"${NEW}\"/" "$f" && rm -f "$f.bak"
  echo "updated $f (domain = \"$NEW\")"
done

OLD_RE="${OLD//./\\.}"
grep -rlF \
  --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=.terraform --exclude-dir=checkov-env \
  --exclude=set-domain.sh --exclude=README.md \
  -- "$OLD" . | while read -r f; do
  sed -i.bak "s/${OLD_RE}/${NEW}/g" "$f" && rm -f "$f.bak"
  echo "updated $f"
done

echo
echo "Done. Next: apply terraform/global, delegate DNS at your registrar (README step 4),"
echo "apply the environments, re-run scripts/platform-install.sh (installs ExternalDNS), then redeploy the apps."
