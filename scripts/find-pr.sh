#!/usr/bin/env bash
# find-pr.sh <pr>
#
# Reads the PR the promote action lands and writes its head ref, head commit
# and base ref to $GITHUB_OUTPUT. A run started by the `promote` label already
# has them in the event; a run started by hand (workflow_dispatch) has only the
# number. Fails unless the PR is open, ready for review and from this repo.
#
# EVENT_HEAD_SHA, when set, is the commit the label was added on: the checks
# are waited for on that commit, not on anything pushed after.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

pr=${1:?usage: find-pr.sh <pr>}

out=$(gh pr view "$pr" --json state,isDraft,isCrossRepository,headRefName,headRefOid,baseRefName 2>&1) ||
  fail "Couldn't read PR #$pr from GitHub: $out"

state=$(jq -r .state <<<"$out")
[[ $state == OPEN ]] || fail "PR #$pr is $(tr "[:upper:]" "[:lower:]" <<<"$state"), so there's nothing to promote."
[[ $(jq -r .isDraft <<<"$out") == false ]] || fail "PR #$pr is a draft. Mark it ready for review, then try again."
[[ $(jq -r .isCrossRepository <<<"$out") == false ]] || fail "PR #$pr comes from a fork. Only branches in this repo can be promoted."

{
  echo "head-ref=$(jq -r .headRefName <<<"$out")"
  echo "head-sha=${EVENT_HEAD_SHA:-$(jq -r .headRefOid <<<"$out")}"
  echo "base-ref=$(jq -r .baseRefName <<<"$out")"
} >>"${GITHUB_OUTPUT:-/dev/stdout}"
