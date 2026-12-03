#!/usr/bin/env bash
# Lands a PR between release branches, which the merge button can't: people
# may only squash, and a squash would copy the changes without the history,
# so the branches couldn't reach each other's release tags. The release app's
# token this runs with is the only thing allowed past the "Require PR" rule.
#
# Promotions go up the ladder (integration → beta → stable, beta optional)
# and are always fast-forwards: the promoted branch becomes exactly the
# commit that was tested, and its tag lands on a commit every branch below
# already has. One fails when the target has commits of its own, which only
# happens after a hotfix whose sync hasn't landed yet.
#
# Syncs go down (stable → beta → integration), as do sync/* branches carrying
# a merge resolved by hand into the integration branch or beta. They
# fast-forward when they can and merge otherwise. The release workflow syncs
# on its own, so a down PR is only needed when that failed.
#
# Usage: promote.sh <head branch> <head commit> <base branch> <pr number>
set -euo pipefail
source "$(dirname "$0")/lib.sh"

head=$1
head_sha=$2
base=$3
pr=$4

from=$(rung "$head")
to=$(rung "$base")
if [[ -n $from && -n $to && $from -lt $to ]]; then
  mode=ff-only
elif [[ -n $from && -n $to && $from -gt $to ]]; then
  mode=ff
elif [[ $head == sync/* && -n $to && $base != stable ]]; then
  mode=ff
else
  fail "$head → $base isn't a promotion. Promotions go $INTEGRATION → beta → stable (beta can be skipped), syncs go back down, and sync/* branches go into $INTEGRATION or beta."
fi

git fetch --quiet origin "+refs/heads/$head:refs/remotes/origin/$head"
if [[ $(git rev-parse "origin/$head") != "$head_sha" ]]; then
  fail "$head has moved since the label was added. Add it again once the new commits' checks pass."
fi

echo "Landing $head in $base."
status=0
land "$base" "$head_sha" "Merge $head into $base (#$pr)" "$mode" || status=$?
case $status in
  0) ;;
  1) fail "Merging $head into $base conflicts. Merge it by hand on a sync/ branch, open a PR from that into $base, and add the label there." ;;
  3) fail "$base has commits $head doesn't, so it can't be fast-forwarded: a hotfix that hasn't been synced down yet. Land the sync first (see any open \"by hand\" issue, or open a PR from $base into $head and add the label), then add the label here again." ;;
  *) fail "Couldn't push to $base." ;;
esac
