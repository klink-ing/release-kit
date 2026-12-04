#!/usr/bin/env bash
# Scenario tests for promote.sh and sync-branches.sh, against a scratch bare
# origin. Each scenario starts from a fresh ladder: main, beta and stable all
# at one commit.
set -uo pipefail

kit=$(cd "$(dirname "$0")/.." && pwd)
scripts=$kit/scripts
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global init.defaultBranch main
git config --global user.name test
git config --global user.email test@example.com
unset RUNNER_TEMP GITHUB_OUTPUT

passed=0
failed=0
ok() {
  echo "ok - $1"
  passed=$((passed + 1))
}
not_ok() {
  echo "not ok - $1"
  failed=$((failed + 1))
}
check() { # check <description> <command...>
  [[ -n ${DEBUG:-} ]] && echo "  out: ${out:-}" | head -12
  local description=$1
  shift
  if "$@"; then ok "$description"; else not_ok "$description"; fi
}

# fresh [integration]: a new origin with the ladder at one commit, and a clone
# in $work/clone that the scripts run in. A second clone, $work/dev, makes
# commits the way people would.
fresh() {
  local integration=${1:-main}
  rm -rf "$work/origin.git" "$work/clone" "$work/dev"
  git init --quiet --bare "$work/origin.git"
  git -C "$work/origin.git" symbolic-ref HEAD "refs/heads/$integration"
  git clone --quiet "$work/origin.git" "$work/dev" 2>/dev/null
  (
    cd "$work/dev"
    git switch --quiet -c "$integration"
    echo base >file
    git add file
    git commit --quiet -m "feat: base"
    git push --quiet origin "$integration" "$integration:beta" "$integration:stable"
  )
  git clone --quiet "$work/origin.git" "$work/clone"
  export RELEASE_INTEGRATION_BRANCH=$integration
}

# commit <branch> <message> [file content]: a commit on origin's branch.
commit() {
  (
    cd "$work/dev"
    git fetch --quiet origin
    git switch --quiet --detach "origin/$1"
    echo "${3:-$2}" >>"${4:-file}"
    git add -A
    git commit --quiet -m "$2"
    git push --quiet origin "HEAD:refs/heads/$1"
  )
}

tip() { git -C "$work/origin.git" rev-parse "refs/heads/$1"; }
contains() { git -C "$work/origin.git" merge-base --is-ancestor "$(tip "$2")" "$(tip "$1")"; }
promote() { (cd "$work/clone" && "$scripts/promote.sh" "$1" "$(tip "$1")" "$2" 1 2>&1); }
sync() { (cd "$work/clone" && "$scripts/sync-branches.sh" "$1" "$(tip "$1")" 2>&1); }

echo "# promotions fast-forward"
fresh
commit main "feat: one"
out=$(promote main stable)
check "main → stable fast-forwards stable to main's commit" [ "$(tip stable)" = "$(tip main)" ]
check "and says so" grep -q "Fast-forwarded stable" <<<"$out"

fresh
commit main "feat: one"
promote main beta >/dev/null
commit main "feat: two"
promote beta stable >/dev/null
check "main → beta → stable leaves stable at beta's commit, behind main" \
  bash -c "[ '$(tip stable)' = '$(tip beta)' ] && [ '$(tip stable)' != '$(tip main)' ]"
check "with stable an ancestor of main" contains main stable

fresh
commit main "feat: one"
out=$(promote main stable)
out=$(promote main stable)
check "promoting what stable already has is a no-op" grep -q "already contains it" <<<"$out"

echo "# a hotfix blocks promotion until it's synced"
fresh
commit main "feat: one"
commit stable "fix: hot" "hot" hotfile
out=$(promote main stable)
status=$?
check "main → stable fails when stable has a hotfix main lacks" [ $status -ne 0 ]
check "and says to land the sync first" grep -q "hotfix that hasn't been synced down yet" <<<"$out"
check "without moving stable" bash -c "git -C '$work/origin.git' log -1 --format=%s stable | grep -q 'fix: hot'"

out=$(sync stable)
check "syncing stable merges the hotfix into main" contains main stable
check "with a merge commit titled for it" \
  bash -c "git -C '$work/origin.git' log -1 --format=%s main | grep -qx 'Merge stable into main'"
check "and fast-forwards beta, which had nothing of its own" [ "$(tip beta)" = "$(tip stable)" ]
promote main stable >/dev/null
check "then main → stable fast-forwards again" [ "$(tip stable)" = "$(tip main)" ]

echo "# syncs"
fresh
commit main "feat: one"
promote main stable >/dev/null
out=$(sync stable)
check "after a promotion, syncing stable leaves main alone" grep -q "main already contains it" <<<"$out"
check "and brings a skipped beta up to stable" [ "$(tip beta)" = "$(tip stable)" ]

fresh
git -C "$work/origin.git" update-ref -d refs/heads/beta
(cd "$work/clone" && git fetch --quiet --prune)
commit stable "fix: hot" "hot" hotfile
out=$(sync stable)
check "a repo without beta skips it" grep -q "There's no beta branch" <<<"$out"
check "and still syncs main" contains main stable

fresh
commit main "feat: one" "main's line"
commit stable "fix: hot" "stable's line"
out=$(cd "$work/clone" && GITHUB_OUTPUT=$work/out "$scripts/sync-branches.sh" stable "$(tip stable)" 2>&1)
status=$?
check "a conflicting sync fails" [ $status -ne 0 ]
check "and lists main in the conflicts output" grep -qx "conflicts=main" "$work/out"
check "after syncing the others" [ "$(tip beta)" = "$(tip stable)" ]
rm -f "$work/out"

fresh
commit stable "fix: hot"
sha=$(tip stable)
commit stable "fix: hot two"
out=$(cd "$work/clone" && "$scripts/sync-branches.sh" stable "$sha" 2>&1)
check "a sync for a commit the branch has moved past leaves it to the newer run" \
  grep -q "has moved on" <<<"$out"

fresh
out=$(sync main)
check "nothing sits below the integration branch" grep -q "Nothing sits below main" <<<"$out"

echo "# down PRs and sync/* branches"
fresh
commit main "feat: one" "main's line"
commit stable "fix: hot" "stable's line"
(
  cd "$work/dev"
  git fetch --quiet origin
  git switch --quiet -c sync/stable-into-main origin/main
  git merge --quiet origin/stable >/dev/null 2>&1
  echo resolved >file
  git commit --quiet -am "Merge stable into main"
  git push --quiet origin sync/stable-into-main
)
promote sync/stable-into-main main >/dev/null
check "a hand-resolved sync/* branch fast-forwards into main" \
  [ "$(tip main)" = "$(tip sync/stable-into-main)" ]
out=$(promote sync/stable-into-main stable)
check "but never into stable" grep -q "isn't a promotion" <<<"$out"

fresh
commit stable "fix: hot" "hot" hotfile
promote stable main >/dev/null
check "a stable → main PR syncs down" contains main stable

echo "# what isn't a promotion"
fresh
commit main "feat: one"
for pair in "fix/x stable" "main main" "stable stable"; do
  read -r head base <<<"$pair"
  (cd "$work/dev" && git push --quiet origin "main:refs/heads/fix/x" 2>/dev/null)
  out=$(promote "$head" "$base")
  check "$head → $base is refused" grep -q "isn't a promotion" <<<"$out"
done

echo "# a head that moves after the label is added"
fresh
commit main "feat: one"
sha=$(tip main)
commit main "feat: two"
out=$(cd "$work/clone" && GITHUB_OUTPUT=$work/output "$scripts/promote.sh" main "$sha" stable 1 2>&1)
check "a head that moved on lands the labeled commit" [ "$(tip stable)" = "$sha" ]
check "and says the newer commits aren't included" grep -q "newer ones aren't included" <<<"$out"
check "and tells the action, which closes the PR" grep -qx "moved-on=true" "$work/output"

fresh
commit main "feat: one"
rm -f "$work/output"
GITHUB_OUTPUT=$work/output promote main stable >/dev/null
check "a head that didn't move tells the action so" grep -qx "moved-on=false" "$work/output"

fresh
commit main "feat: one"
sha=$(tip main)
(cd "$work/dev" && git push --quiet -f origin "$(tip stable):refs/heads/main")
commit main "feat: other"
out=$(cd "$work/clone" && "$scripts/promote.sh" main "$sha" stable 1 2>&1)
check "a head rewritten after labeling is refused" grep -q "was rewritten after the label" <<<"$out"
check "and stable doesn't move" [ "$(tip stable)" != "$sha" ]

echo "# another integration branch"
fresh master
commit master "feat: one"
promote master stable >/dev/null
check "master → stable fast-forwards when master is the integration branch" \
  [ "$(tip stable)" = "$(tip master)" ]
commit stable "fix: hot" "hot" hotfile
sync stable >/dev/null
check "and syncs stable into master" contains master stable

echo "# finding the PR for a run by hand"
# A stub gh that prints $PR_JSON for `gh pr view`.
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$PR_JSON"
STUB
chmod +x "$work/bin/gh"
find_pr() { (PATH="$work/bin:$PATH" GITHUB_OUTPUT=/dev/stdout "$scripts/find-pr.sh" 7 2>&1); }
pr_json() { # pr_json <state> <draft> <cross-repo>
  echo "{\"state\":\"$1\",\"isDraft\":$2,\"isCrossRepository\":$3,\"headRefName\":\"main\",\"headRefOid\":\"abc\",\"baseRefName\":\"beta\"}"
}

out=$(PR_JSON=$(pr_json OPEN false false) find_pr)
check "an open PR gives its head and base" \
  [ "$out" = $'head-ref=main\nhead-sha=abc\nbase-ref=beta' ]
out=$(PR_JSON=$(pr_json OPEN false false) EVENT_HEAD_SHA=def find_pr)
check "the labeled commit wins over the PR's current head" grep -qx "head-sha=def" <<<"$out"
out=$(PR_JSON=$(pr_json MERGED false false) find_pr)
check "a merged PR is refused" grep -q "is merged, so there's nothing to promote" <<<"$out"
out=$(PR_JSON=$(pr_json OPEN true false) find_pr)
check "a draft is refused" grep -q "is a draft" <<<"$out"
out=$(PR_JSON=$(pr_json OPEN false true) find_pr)
check "a fork's PR is refused" grep -q "comes from a fork" <<<"$out"

echo
echo "$passed passed, $failed failed"
[[ $failed -eq 0 ]]
