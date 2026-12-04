#!/usr/bin/env bash
# Propose a new frontend or backend image for staging by opening (or updating)
# ONE pull request that edits releases/staging.yaml.
#
#   usage: staging-release-pr.sh <frontend|backend> <sha256:digest> [git_sha] [api_contract_version]
#
# This script never pushes to main and never merges. A human reviews and merges
# the PR, and the `staging` workflow deploys on that merge.
#
# The PR lives on one bot branch ($RELEASE_PR_BRANCH, default release/staging-next),
# so frontend and backend updates accumulate into one FE+BE pair that is tested together.
#
# Concurrent runs (frontend and backend CI finishing at the same time) are safe:
#   1. Each attempt rebuilds the file from the latest main, so the other component's
#      digest in main is always kept.
#   2. If the PR is open, the other component's *pending* change is carried over from
#      the branch (per field: the branch value is kept only if it differs from the
#      merge base, so a newer value merged to main is never rolled back).
#   3. The push uses --force-with-lease against the exact branch tip that was read.
#      If another run pushed in between, the push is rejected and the attempt is
#      repeated from step 1 with the new tip.
#
# Requires: git, yq (mikefarah v4), gh (authenticated with GH_TOKEN), run inside a
# clone of this repository whose remote $RELEASE_PR_REMOTE points at GitHub.
set -euo pipefail

COMPONENT="${1:?usage: staging-release-pr.sh <frontend|backend> <sha256:digest> [git_sha] [api_contract_version]}"
DIGEST="${2:?digest required}"
GIT_SHA="${3:-}"
CONTRACT="${4:-}"

FILE="releases/staging.yaml"
BRANCH="${RELEASE_PR_BRANCH:-release/staging-next}"
BASE="${RELEASE_PR_BASE:-main}"
REMOTE="${RELEASE_PR_REMOTE:-origin}"
ATTEMPTS="${RELEASE_PR_ATTEMPTS:-5}"
APP_OWNER="${APP_REPO_OWNER:-${GITHUB_REPOSITORY_OWNER:-}}"

# ---- input validation (the values arrive in a repository_dispatch payload) ----
[[ "$COMPONENT" =~ ^(frontend|backend)$ ]] || { echo "component must be frontend or backend, got: $COMPONENT" >&2; exit 1; }
[[ "$DIGEST" =~ ^sha256:[a-f0-9]{64}$ ]] || { echo "digest must look like sha256:<64 hex chars>, got: $DIGEST" >&2; exit 1; }
[[ -z "$GIT_SHA" || "$GIT_SHA" =~ ^[0-9a-f]{40}$ ]] || { echo "git_sha must be a full 40-char commit SHA, got: $GIT_SHA" >&2; exit 1; }
if [[ -n "$CONTRACT" ]]; then
  [[ "$COMPONENT" == "backend" ]] || { echo "api_contract_version can only be set by the backend" >&2; exit 1; }
  [[ "$CONTRACT" =~ ^[0-9A-Za-z][0-9A-Za-z._-]{0,31}$ ]] || { echo "bad api_contract_version: $CONTRACT" >&2; exit 1; }
fi

if [[ "$COMPONENT" == "frontend" ]]; then OTHER="backend"; else OTHER="frontend"; fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Read a field of $FILE at a git revision ("" if the revision or field is missing).
field_at() {
  local rev="$1" path="$2"
  git show "$rev:$FILE" 2>/dev/null | yq -r "$path // \"\"" - 2>/dev/null || true
}
# Read / write a field of the working copy of the file.
get() { yq -r "$1 // \"\"" "$WORK/staging.yaml"; }
set_field() { P="$1" V="$2" yq -i 'eval(strenv(P)) = strenv(V)' "$WORK/staging.yaml"; }

short() { if [[ -n "$1" ]]; then echo "${1:7:12}"; else echo "none"; fi; }

# The fields that make up a release, apart from the generated .release name.
FIELDS=(.frontend.digest .frontend.git_sha .backend.digest .backend.git_sha .api_contract_version)

same_release() { # <rev>: does the working file match $FILE at <rev> on every FIELD?
  local f
  for f in "${FIELDS[@]}"; do
    [[ "$(get "$f")" == "$(field_at "$1" "$f")" ]] || return 1
  done
}

open_pr() {
  gh pr list --head "$BRANCH" --base "$BASE" --state open --json number --jq '.[0].number // empty'
}

pushed=""
for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
  echo "::group::attempt $attempt"
  git fetch --quiet --no-tags "$REMOTE" "+refs/heads/$BASE:refs/remotes/$REMOTE/$BASE"
  main="$(git rev-parse "refs/remotes/$REMOTE/$BASE")"

  # The lease: the branch tip we build on. Empty means "the branch must not exist yet".
  lease=""
  if git fetch --quiet --no-tags "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH" 2>/dev/null; then
    lease="$(git rev-parse "refs/remotes/$REMOTE/$BRANCH")"
  fi
  pr="$(open_pr)"

  # 1. Start from main.
  git show "$main:$FILE" > "$WORK/staging.yaml"

  # 2. Carry over still-pending changes from an open PR (never from a merged/closed one).
  if [[ -n "$pr" && -n "$lease" ]]; then
    mb="$(git merge-base "$main" "$lease" || true)"
    carry=(".$OTHER.digest" ".$OTHER.git_sha")
    [[ -n "$CONTRACT" ]] || carry+=(.api_contract_version)
    for f in "${carry[@]}"; do
      pending="$(field_at "$lease" "$f")"
      if [[ -z "$mb" || "$pending" != "$(field_at "$mb" "$f")" ]]; then
        set_field "$f" "$pending"
      fi
    done
  fi

  # 3. Apply this update.
  set_field ".$COMPONENT.digest" "$DIGEST"
  set_field ".$COMPONENT.git_sha" "$GIT_SHA"
  [[ -z "$CONTRACT" ]] || set_field .api_contract_version "$CONTRACT"

  if same_release "$main"; then
    echo "main already has this release content - nothing to propose."
    echo "::endgroup::"
    exit 0
  fi
  if [[ -n "$pr" && -n "$lease" ]] && same_release "$lease"; then
    echo "PR #$pr already proposes exactly this - nothing to do."
    pushed="$lease"
    echo "::endgroup::"
    break
  fi

  release="$(date -u +%Y%m%d-%H%M)-fe$(short "$(get .frontend.digest)")-be$(short "$(get .backend.digest)")"
  set_field .release "$release"

  # Build the commit on top of main without touching the checked-out working tree.
  blob="$(git hash-object -w "$WORK/staging.yaml")"
  export GIT_INDEX_FILE="$WORK/index"
  git read-tree "$main"
  git update-index --cacheinfo "100644,$blob,$FILE"
  tree="$(git write-tree)"
  unset GIT_INDEX_FILE
  commit="$(git commit-tree "$tree" -p "$main" -m "staging: release $release" \
    -m "frontend: $(get .frontend.digest) (${APP_OWNER}/frontend@$(get .frontend.git_sha))" \
    -m "backend: $(get .backend.digest) (${APP_OWNER}/backend@$(get .backend.git_sha))" \
    -m "Triggered by a new $COMPONENT image. Opened by automation; merging deploys to staging.")"

  if git push --quiet --force-with-lease="refs/heads/$BRANCH:$lease" "$REMOTE" "$commit:refs/heads/$BRANCH"; then
    pushed="$commit"
    echo "pushed $commit to $BRANCH (release $release)"
    echo "::endgroup::"
    break
  fi
  echo "push lost a race with another update - retrying"
  echo "::endgroup::"
  sleep $((attempt * 2 + RANDOM % 3))
done

[[ -n "$pushed" ]] || { echo "could not update $BRANCH after $ATTEMPTS attempts" >&2; exit 1; }

# ---- open or refresh the PR --------------------------------------------------------
# Describe the branch as it is NOW (another run may have pushed after us).
git fetch --quiet --no-tags "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH"
tip="refs/remotes/$REMOTE/$BRANCH"
main="refs/remotes/$REMOTE/$BASE"
release="$(field_at "$tip" .release)"

commit_link() { # <component> <sha>
  if [[ -n "$2" && -n "$APP_OWNER" ]]; then echo "[\`${2:0:12}\`](https://github.com/$APP_OWNER/$1/commit/$2)"; else echo "${2:-n/a}"; fi
}
row() { # <component>
  local now new now_sha new_sha mark=""
  now="$(field_at "$main" ".$1.digest")"; new="$(field_at "$tip" ".$1.digest")"
  now_sha="$(field_at "$main" ".$1.git_sha")"; new_sha="$(field_at "$tip" ".$1.git_sha")"
  [[ "$now" == "$new" ]] || mark=" **(changed)**"
  echo "| $1$mark | \`${now:-none}\` $(commit_link "$1" "$now_sha") | \`${new:-none}\` $(commit_link "$1" "$new_sha") |"
}
compare_link() { # <component>
  local from to
  from="$(field_at "$main" ".$1.git_sha")"; to="$(field_at "$tip" ".$1.git_sha")"
  if [[ -n "$from" && -n "$to" && "$from" != "$to" && -n "$APP_OWNER" ]]; then
    echo "- $1 changes: https://github.com/$APP_OWNER/$1/compare/$from...$to"
  fi
}

{
  echo "Automated staging release proposal: \`$release\`."
  echo ""
  echo "| component | in staging now | proposed |"
  echo "|---|---|---|"
  row frontend
  row backend
  echo "| api_contract_version | \`$(field_at "$main" .api_contract_version)\` | \`$(field_at "$tip" .api_contract_version)\` |"
  echo ""
  compare_link frontend
  compare_link backend
  echo ""
  echo "**Merging this PR deploys both images to staging**, runs the smoke, contract and e2e tests, and tags them \`tested-$release\`."
  echo ""
  echo "This PR is maintained by automation. New frontend/backend builds from \`main\` update it in place,"
  echo "so it always holds the latest pending pair. Commits pushed to \`$BRANCH\` by hand are overwritten:"
  echo "to change the proposal, close this PR and open your own."
} > "$WORK/body.md"

title="staging: release $release"
pr="$(open_pr)"
if [[ -z "$pr" ]]; then
  # Another run may create it at the same moment; if so, fall through to editing it.
  gh pr create --base "$BASE" --head "$BRANCH" --title "$title" --body-file "$WORK/body.md" || true
  pr="$(open_pr)"
  [[ -n "$pr" ]] || { echo "failed to open a PR for $BRANCH" >&2; exit 1; }
fi
gh pr edit "$pr" --title "$title" --body-file "$WORK/body.md" >/dev/null
url="$(gh pr view "$pr" --json url --jq .url)"
echo "PR #$pr: $url"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  { echo "### Staging release PR: $url"; echo ""; cat "$WORK/body.md"; } >> "$GITHUB_STEP_SUMMARY"
fi
