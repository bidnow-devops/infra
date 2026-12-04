#!/usr/bin/env bash
set -euo pipefail

CMD="${1:?command required}"
FILE="${2:?release file required}"
# shellcheck source=/dev/null
source "$(cd "$(dirname "$0")/.." && pwd)/config.env"   # PROJECT, AWS_REGION

get() { yq -r "$1 // \"\"" "$FILE"; }

RELEASE="$(get .release)"
CONTRACT="$(get .api_contract_version)"
FE_DIGEST="$(get .frontend.digest)"
BE_DIGEST="$(get .backend.digest)"

validate() {
  local ok=0
  [[ "$RELEASE" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,100}$ ]] || { echo "release '$RELEASE' must be 1-101 chars of A-Z a-z 0-9 . _ -" >&2; ok=1; }
  [[ -n "$CONTRACT" ]] || { echo "api_contract_version is empty" >&2; ok=1; }
  for d in "$FE_DIGEST" "$BE_DIGEST"; do
    [[ "$d" =~ ^sha256:[a-f0-9]{64}$ ]] || { echo "bad digest '$d' (want sha256:<64 hex>)" >&2; ok=1; }
  done
  [[ $ok -eq 0 ]] && echo "$FILE is valid (release $RELEASE)"
  return $ok
}

tag_of() { echo "tested-$RELEASE"; }

has_tag() {
  aws ecr describe-images --region "$AWS_REGION" --repository-name "$1" \
    --image-ids imageDigest="$2" --query 'imageDetails[0].imageTags' --output json \
    | jq -e --arg t "$3" 'index($t) != null' >/dev/null
}

mark_one() {
  local repo="$1" digest="$2" tag manifest media
  tag="$(tag_of)"
  if has_tag "$repo" "$digest" "$tag"; then echo "$repo already tagged $tag"; return 0; fi
  manifest="$(aws ecr batch-get-image --region "$AWS_REGION" --repository-name "$repo" \
    --image-ids imageDigest="$digest" --query 'images[0].imageManifest' --output text)"
  media="$(aws ecr batch-get-image --region "$AWS_REGION" --repository-name "$repo" \
    --image-ids imageDigest="$digest" --query 'images[0].imageManifestMediaType' --output text)"
  aws ecr put-image --region "$AWS_REGION" --repository-name "$repo" \
    --image-tag "$tag" --image-manifest "$manifest" --image-manifest-media-type "$media" >/dev/null
  echo "tagged $repo@$digest as $tag"
}

case "$CMD" in
  validate) validate ;;
  is-empty) [[ -z "$RELEASE" ]] ;;
  export)
    echo "RELEASE=$RELEASE"
    echo "CONTRACT=$CONTRACT"
    echo "FE_DIGEST=$FE_DIGEST"
    echo "BE_DIGEST=$BE_DIGEST"
    ;;
  mark-tested)
    validate >/dev/null
    mark_one "$PROJECT-frontend" "$FE_DIGEST"
    mark_one "$PROJECT-backend" "$BE_DIGEST"
    ;;
  verify-tested)
    validate >/dev/null
    tag="$(tag_of)" failed=0
    for pair in "$PROJECT-frontend:$FE_DIGEST" "$PROJECT-backend:$BE_DIGEST"; do
      repo="${pair%%:*}" digest="${pair#*:}"
      if has_tag "$repo" "$digest" "$tag"; then
        echo "OK    $repo@$digest carries $tag"
      else
        echo "BLOCK $repo@$digest was NOT tested in staging as release $RELEASE" >&2
        failed=1
      fi
    done
    exit $failed
    ;;
  *) echo "unknown command $CMD" >&2; exit 1 ;;
esac
