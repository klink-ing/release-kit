#!/usr/bin/env bash
# Brings a branch that was just released into the branches below it on the
# ladder (stable → beta → integration), when they don't already have it.
#
# After a promotion that's nothing, or a fast-forward of a skipped beta: the
# released commit came from below. It's real work only after a hotfix, a PR
# straight into stable or beta, whose commit the branches below don't have.
# Until they do, they can't reach its tag, and the next promotion couldn't
# fast-forward.
#
# A target that conflicts or can't be pushed is left alone and listed in the
# `conflicts` or `failed` step output, for the report to open an issue about;
# the other targets are still synced.
#
# Usage: sync-branches.sh <released branch> <released commit>
set -euo pipefail
source "$(dirname "$0")/lib.sh"

from=$1
sha=$2

case "$from" in
  stable) targets="beta $INTEGRATION" ;;
  beta) targets="$INTEGRATION" ;;
  *)
    echo "Nothing sits below $from."
    exit 0
    ;;
esac

# semantic-release doesn't fail when its branch has moved past the commit it
# was started for; it skips the release, so this commit may have no tag yet.
# The run for the newer commit, queued behind this one, syncs instead.
remote=$(git ls-remote --exit-code origin "refs/heads/$from" | cut -f1)
if [[ $remote != "$sha" ]]; then
  echo "$from has moved on since this commit; the run for the newer one syncs it."
  exit 0
fi
git fetch --quiet origin "+refs/heads/$from:refs/remotes/origin/$from"

conflicts=""
failed=""
for target in $targets; do
  if ! branch_exists "$target"; then
    echo "There's no $target branch; skipping it."
    continue
  fi
  echo "Syncing $from into $target."
  status=0
  land "$target" "$sha" "Merge $from into $target" ff || status=$?
  case $status in
    0) ;;
    1)
      echo "::error::Merging $from into $target conflicts."
      conflicts="$conflicts $target"
      ;;
    *)
      echo "::error::Couldn't sync $from into $target."
      failed="$failed $target"
      ;;
  esac
done

{
  echo "conflicts=${conflicts# }"
  echo "failed=${failed# }"
} >>"${GITHUB_OUTPUT:-/dev/null}"
[[ -z $conflicts$failed ]]
