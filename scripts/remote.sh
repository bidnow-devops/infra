#!/usr/bin/env bash
# Run one script from THIS repo on a stage's k3s servers, through AWS SSM Run Command.
# A stage with several servers (prod, behind a load balancer) runs it on each in turn, and stops
# at the first failure: the load balancer keeps serving from the others meanwhile.
#
#   usage: remote.sh <nonprod|prod> <script path in repo> [args...]
#   e.g.   remote.sh nonprod scripts/host/deploy.sh backend dev sha256:... dev-abc
#
# No SSH and no open admin port: the server pulls this repo at the exact commit being run
# (GITHUB_SHA in CI, HEAD locally; it must be pushed) and executes the script as root.
# Who may do this is decided by IAM: each deploy role may only target its own stage's server.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "$ROOT/scripts/lib.sh"

STAGE="${1:?usage: remote.sh <nonprod|prod> <script> [args...]}"
SCRIPT="${2:?script path required}"
shift 2
[[ "$STAGE" =~ ^(nonprod|prod)$ ]] || { echo "stage must be nonprod or prod" >&2; exit 1; }
[[ "$SCRIPT" =~ ^scripts/host/[a-z-]+\.sh$ ]] || { echo "only scripts/host/*.sh can run on a server" >&2; exit 1; }
for a in "$@"; do
  [[ "$a" =~ ^[A-Za-z0-9._:/=+-]*$ ]] || { echo "refusing unsafe argument: $a" >&2; exit 1; }
done

REPO="${GITHUB_REPOSITORY:-bidnow-devops/infra}"
SHA="${GITHUB_SHA:-$(git -C "$ROOT" rev-parse HEAD)}"
[[ "$SHA" =~ ^[0-9a-f]{40}$ ]] || { echo "bad commit sha: $SHA" >&2; exit 1; }

COMMAND="set -euo pipefail; d=\$(mktemp -d); trap 'rm -rf \"\$d\"' EXIT; \
curl -fsSL https://codeload.github.com/$REPO/tar.gz/$SHA | tar -xz -C \"\$d\" --strip-components=1; \
cd \"\$d\"; bash $SCRIPT $*"

run_on() {
  local instance="$1" cmd_id status=Pending
  echo "==> $STAGE server $instance: $SCRIPT $* (infra@${SHA:0:12})" >&2
  cmd_id="$(jq -n --arg c "$COMMAND" '{commands: ["bash -c \($c | @sh)"], executionTimeout: ["1200"]}' \
    | aws ssm send-command --region "$AWS_REGION" --instance-ids "$instance" \
        --document-name AWS-RunShellScript --comment "${SCRIPT##*/} $STAGE" \
        --parameters file:///dev/stdin --query Command.CommandId --output text)"

  for _ in $(seq 1 260); do   # up to ~22 minutes
    sleep 5
    status="$(aws ssm get-command-invocation --region "$AWS_REGION" --command-id "$cmd_id" \
      --instance-id "$instance" --query Status --output text 2>/dev/null || echo Pending)"
    [[ "$status" =~ ^(Pending|InProgress|Delayed)$ ]] || break
  done

  aws ssm get-command-invocation --region "$AWS_REGION" --command-id "$cmd_id" --instance-id "$instance" \
    --query '[StandardOutputContent, StandardErrorContent]' --output text
  echo "==> SSM command $cmd_id on $instance: $status" >&2
  [[ "$status" == Success ]]
}

SERVERS="$(servers_of "$STAGE")"   # fails the script if the stage has no server
mapfile -t INSTANCES < <(awk '{print $1}' <<<"$SERVERS")
for instance in "${INSTANCES[@]}"; do
  run_on "$instance"
done
