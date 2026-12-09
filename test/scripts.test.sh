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

echo "# setup wizard: the PR rulesets on the release branches"
# Stubs for the wizard's tools. gh serves GitHub's API from files under $gh:
# rulesets/<id>.json, and other paths as files named after the path. It works
# out rules/branches/<branch> from the rulesets the way GitHub does for exact
# refs, ~ALL and ~DEFAULT_BRANCH (main), or fails when GH_RULES_FAIL is set, and
# a PUT to a ruleset merges into it.
gh=$work/gh
mkdir -p "$work/wizbin"
cat >"$work/wizbin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "variable get") echo Iv1.client; exit 0 ;;
  "secret list") echo RELEASE_BOT_PRIVATE_KEY; exit 0 ;;
  "variable set" | "secret set") cat >/dev/null; exit 0 ;;
esac
shift # api
method=GET path="" filter=""
while (($#)); do
  case $1 in
    -X) method=$2; shift ;;
    --jq) filter=$2; shift ;;
    -f | -F | --input) shift ;;
    -i | --paginate) ;;
    *) path=$1 ;;
  esac
  shift
done
rulesets() { cat "$GH_DIR"/rulesets/*.json 2>/dev/null | jq -s .; }
case $path in
  repos/*/rulesets)
    body=$(rulesets) ;;
  repos/*/rulesets/*)
    file=$GH_DIR/rulesets/${path##*/}.json
    if [[ $method == PUT ]]; then
      jq -s '.[0] * .[1]' "$file" - >"$file.new" && mv "$file.new" "$file"
      exit 0
    fi
    body=$(cat "$file") ;;
  repos/*/rules/branches/*)
    [[ -z ${GH_RULES_FAIL:-} ]] || exit 1
    body=$(rulesets | jq --arg b "${path##*/}" '[.[] | select(.enforcement == "active") | . as $rs
      | select(any(.conditions.ref_name.include[];
          . == "~ALL" or . == "refs/heads/\($b)" or (. == "~DEFAULT_BRANCH" and $b == "main")))
      | .rules[] | . + {ruleset_id: $rs.id}]') ;;
  *)
    [[ $method == GET ]] || { cat >/dev/null; exit 0; }
    file=$GH_DIR/${path//[\/?=&]/_}
    [[ -f $file ]] || exit 1
    body=$(cat "$file") ;;
esac
if [[ -n $filter ]]; then jq -r "$filter" <<<"$body"; else echo "$body"; fi
STUB
printf '#!/usr/bin/env bash\necho %s\n' "'{\"id\":123}'" >"$work/wizbin/curl"
printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf sig\n' >"$work/wizbin/openssl"
printf '#!/usr/bin/env bash\nexit 1\n' >"$work/wizbin/npm"
# The wizard opens pages in a browser, so those commands do nothing here.
for opener in open xdg-open wslview; do printf '#!/usr/bin/env bash\n' >"$work/wizbin/$opener"; done
chmod +x "$work/wizbin"/*

pr_rule='{"type":"pull_request"}'
guard_rule='{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"promotion-guard"}]}}'
# ruleset <id> <name> <includes, JSON> <rules, JSON>: a ruleset the app bypasses.
ruleset() {
  jq -n --argjson id "$1" --arg name "$2" --argjson include "$3" --argjson rules "$4" '{id: $id, name: $name,
    target: "branch", source_type: "Repository", enforcement: "active",
    conditions: {ref_name: {include: $include, exclude: ["refs/heads/old"]}}, rules: $rules,
    bypass_actors: [{actor_id: 123, actor_type: "Integration", bypass_mode: "always"}]}' \
    >"$gh/rulesets/$1.json"
}
# wizard_repo: o/r with steps 1-3 and 6-9 done, stable created, the kit's
# workflows merged (so step 5 runs) and no rulesets yet.
wizard_repo() {
  rm -rf "$gh" "$work/config"
  mkdir -p "$gh/rulesets" "$work/config/release-kit"
  echo '{"id":123}' >"$gh/apps_release-bot"
  echo '{"branch_policies":[{"name":"main"},{"name":"beta"},{"name":"stable"}]}' \
    >"$gh/repos_o_r_environments_branch-bot_deployment-branch-policies"
  echo '{}' >"$gh/repos_o_r_branches_stable"
  echo '{}' >"$gh/repos_o_r_contents_.github_workflows_promotion-guard.yml_ref_main"
  echo "-----BEGIN PRIVATE KEY-----" >"$work/key.pem"
  printf '%s\n' RELEASE_APP_ID=123 RELEASE_APP_CLIENT_ID=Iv1.client RELEASE_APP_SLUG=release-bot \
    "RELEASE_APP_KEY_FILE=$work/key.pem" NPM_PACKAGE__o_r=- DOCS_DONE__o_r=done \
    >"$work/config/release-kit/wizard.env"
}
wizard() {
  (PATH="$work/wizbin:$PATH" GH_DIR=$gh XDG_CONFIG_HOME=$work/config \
    "$scripts/setup-wizard.sh" o/r "$@" 2>&1)
}
step_line() { grep -E "^  . $1\. " <<<"$out"; }

wizard_repo
ruleset 1 "Require PR" '["~DEFAULT_BRANCH","refs/heads/stable"]' "[$pr_rule,$guard_rule]"
out=$(wizard --check)
check "PR rules on main and stable pass step 4" grep -q '^  ✓ 4\.' <<<"$(step_line 4)"
check "and the guard on both passes step 5" grep -q '^  ✓ 5\.' <<<"$(step_line 5)"

wizard_repo
ruleset 1 "Require PR" '["~DEFAULT_BRANCH","refs/heads/beta"]' "[$pr_rule,$guard_rule]"
out=$(wizard --check)
check "stable without a PR rule leaves step 4 to do" grep -q '^  • 4\..*stable' <<<"$(step_line 4)"
check "and stable without the guard leaves step 5 to do" grep -q '^  • 5\..*stable' <<<"$(step_line 5)"

wizard_repo
echo '{}' >"$gh/repos_o_r_branches_beta"
ruleset 1 "Require PR" '["~DEFAULT_BRANCH","refs/heads/stable"]' "[$pr_rule,$guard_rule]"
out=$(wizard --check)
check "a beta branch without a PR rule leaves step 4 to do" grep -q '^  • 4\..*beta' <<<"$(step_line 4)"

wizard_repo
ruleset 1 "Require PR" '["~ALL"]' "[$pr_rule]"
ruleset 2 "Checks" '["~DEFAULT_BRANCH"]' "[$guard_rule]"
out=$(wizard --check)
check "the guard required on main alone leaves step 5 to do" grep -q '^  • 5\..*stable' <<<"$(step_line 5)"

wizard_repo
rm "$gh/repos_o_r_contents_.github_workflows_promotion-guard.yml_ref_main"
ruleset 1 "Require PR" '["~DEFAULT_BRANCH"]' "[$pr_rule]"
out=$(printf '\ny\n\n' | wizard)
has() { jq -e "$1" "$gh/rulesets/$2.json" >/dev/null; } # has <jq condition> <ruleset id>
check "step 4 adds stable to Require PR" \
  has '.conditions.ref_name == {include: ["~DEFAULT_BRANCH", "refs/heads/stable"], exclude: ["refs/heads/old"]}' 1
check "and then passes" grep -q '^  ✓ 4\.' <<<"$(step_line 4 | tail -n1)"

wizard_repo
ruleset 1 "Require PR" '["~DEFAULT_BRANCH"]' "[$pr_rule,$guard_rule]"
ruleset 2 "Require 1 Approval" '["refs/heads/stable"]' "[$pr_rule]"
out=$(printf '\ny\n\n' | wizard)
check "step 5 adds stable to the ruleset that requires the guard" \
  has '.conditions.ref_name.include == ["~DEFAULT_BRANCH", "refs/heads/stable"]' 1
check "without requiring the guard twice" \
  has '[.rules[].parameters.required_status_checks[]?] | length == 1' 1
check "and then passes" grep -q '^  ✓ 5\.' <<<"$(step_line 5 | tail -n1)"

wizard_repo
ruleset 1 "Require PR" '["~DEFAULT_BRANCH","refs/heads/stable"]' "[$pr_rule,$guard_rule]"
before=$(cat "$gh/rulesets/1.json")
out=$(yes '' | head -n 40 | wizard --redo)
check "--redo leaves rulesets that are already right alone" [ "$(cat "$gh/rulesets/1.json")" = "$before" ]
check "and says steps 4 and 5 are done" grep -q '✓ promotion-guard is required on main and stable' <<<"$out"

wizard_repo
ruleset 1 "Require PR" '["~DEFAULT_BRANCH","refs/heads/stable"]' "[$pr_rule,$guard_rule]"
out=$(GH_RULES_FAIL=1 wizard --check)
check "rules GitHub doesn't return block step 4 rather than read as missing" \
  grep -q "^  – 4\..*didn't return the rules on main and stable" <<<"$(step_line 4)"

echo
echo "$passed passed, $failed failed"
[[ $failed -eq 0 ]]
