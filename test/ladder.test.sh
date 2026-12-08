#!/usr/bin/env bash
# Runs the real semantic-release, with the kit's branches and versioning,
# through a whole ladder against a scratch origin: alpha releases, a
# fast-forward promotion to beta and then to stable, a hotfix and its sync,
# and a promotion that skips beta. Checks the tags each run makes.
#
# Needs Node 26.13 or later (semantic-release 26), the kit's dependencies, and
# pnpm, which the workspace scenario packs with.
set -uo pipefail

kit=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
origin=$work/origin.git
dev=$work/dev

export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global init.defaultBranch main
git config --global user.name test
git config --global user.email test@example.com

passed=0
failed=0
expect_tag() { # expect_tag <description> <tag>
  if git -C "$origin" rev-parse -q --verify "refs/tags/$2" >/dev/null; then
    echo "ok - $1 ($2)"
    passed=$((passed + 1))
  else
    echo "not ok - $1: no $2; tags are $(git -C "$origin" tag | tr '\n' ' ')"
    failed=$((failed + 1))
  fi
}
expect_no_new_tag() { # expect_no_new_tag <description> <tag count before>
  local now
  now=$(git -C "$origin" tag | wc -l | tr -d ' ')
  if [[ $now == "$2" ]]; then
    echo "ok - $1"
    passed=$((passed + 1))
  else
    echo "not ok - $1: tags went from $2 to $now"
    failed=$((failed + 1))
  fi
}
tags() { git -C "$origin" tag | wc -l | tr -d ' '; }

# release <branch>: runs semantic-release on origin's branch, as CI would
# after a push. The environment is cleared so CI detection can't pick a
# branch from a surrounding GitHub Actions run.
release() {
  (
    cd "$dev"
    git fetch --quiet origin
    git switch --quiet -C "$1" "origin/$1"
    env -i HOME="$HOME" PATH="$PATH" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      RELEASE_INTEGRATION_BRANCH=main ${TAG_FORMAT:+RELEASE_TAG_FORMAT="$TAG_FORMAT"} \
      ${PKG_ROOTS:+RELEASE_PKG_ROOTS="$PKG_ROOTS"} ${PACK:+RELEASE_LADDER_PACK=1} \
      node "$kit/node_modules/semantic-release/bin/semantic-release.js" \
      --no-ci --extends "$kit/test/ladder.config.mjs" --repository-url "file://$origin" \
      >"$work/last.log" 2>&1 || { echo "semantic-release failed on $1:"; cat "$work/last.log"; }
  )
}

# commit <branch> <message>: a commit on origin's branch.
commit() {
  (
    cd "$dev"
    git fetch --quiet origin
    git switch --quiet --detach "origin/$1"
    echo "$2" >>"file-$1"
    git add -A
    git commit --quiet -m "$2"
    git push --quiet origin "HEAD:refs/heads/$1"
  )
}

# ff <from> <to>: what the promote bot does.
ff() {
  git -C "$dev" fetch --quiet origin
  git -C "$dev" push --quiet origin "refs/remotes/origin/$1:refs/heads/$2"
}

# merge_down <from> <to>: what the sync does after a hotfix.
merge_down() {
  (
    cd "$dev"
    git fetch --quiet origin
    git switch --quiet --detach "origin/$2"
    git merge --quiet --no-ff --no-edit -m "Merge $1 into $2" "origin/$1"
    git push --quiet origin "HEAD:refs/heads/$2"
  )
}

git init --quiet --bare "$origin"
git clone --quiet "$origin" "$dev" 2>/dev/null
(
  cd "$dev"
  git switch --quiet -c main
  echo base >file
  git add file
  git commit --quiet -m "feat: base"
  git push --quiet origin main main:stable main:beta
)

echo "# the first stable release, then alphas"
release stable
expect_tag "stable makes the first release" v1.0.0
commit main "feat: two"
release main
expect_tag "a feature on main is the next minor's first alpha" v1.1.0-alpha.1
commit main "fix: three"
release main
expect_tag "a fix on main is the next alpha" v1.1.0-alpha.2

echo "# promote main → beta → stable"
ff main beta
release beta
expect_tag "beta, fast-forwarded to main, makes the first beta" v1.1.0-beta.1
commit main "feat: four"
release main
expect_tag "main carries on with alphas" v1.1.0-alpha.3
ff beta stable
release stable
expect_tag "stable, fast-forwarded to beta, releases the minor" v1.1.0
n=$(tags)
release beta
expect_no_new_tag "beta has nothing new to release" "$n"
commit main "feat: five"
release main
expect_tag "main sees stable's tag and starts the next minor" v1.2.0-alpha.1

echo "# a hotfix on stable, synced down"
commit stable "fix: hot"
release stable
expect_tag "a fix on stable is a patch" v1.1.1
ff stable beta
merge_down stable main
n=$(tags)
release beta
expect_no_new_tag "beta, fast-forwarded to the hotfix, releases nothing" "$n"
release main
expect_tag "main gets the hotfix in its next alpha" v1.2.0-alpha.2

echo "# promote main → stable, skipping beta"
ff main stable
release stable
expect_tag "stable, fast-forwarded to main, releases the next minor" v1.2.0
commit main "feat!: six"
release main
expect_tag "a breaking change on main starts the next major's alphas" v2.0.0-alpha.1

echo "# a fork that follows upstream's versions under its own tag prefix"
# The fork holds upstream's v* tags. Its package mirrors upstream's
# major.minor and owns the patch, tagged solid-v*. A seed tag marks the
# version before the first one it publishes.
origin=$work/fork.git
dev=$work/fork
git init --quiet --bare "$origin"
git clone --quiet "$origin" "$dev" 2>/dev/null
(
  cd "$dev"
  git switch --quiet -c main
  echo upstream >file
  git add file
  git commit --quiet -m "[core] Upstream work"
  git tag v1.7.0
  git commit --quiet --allow-empty -m "[core] More upstream work"
  git tag v1.9.0
  git tag solid-v1.8.0
  git push --quiet origin main main:stable --tags
)
export TAG_FORMAT='solid-v${version}'
commit main "feat: port upstream 1.9"
release main
expect_tag "the port's first feat is upstream's minor, as an alpha" solid-v1.9.0-alpha.1
commit main "fix: a Solid-only fix"
release main
expect_tag "a fix is the next alpha" solid-v1.9.0-alpha.2
ff main stable
release stable
expect_tag "promoting releases upstream's minor" solid-v1.9.0
commit main "fix: another Solid-only fix"
release main
expect_tag "a fix after it is the port's own patch" solid-v1.9.1-alpha.1
ff main stable
release stable
expect_tag "and releases as that patch" solid-v1.9.1
commit main "feat: sync upstream 1.10.0"
release main
expect_tag "a sync of upstream's next minor starts its alphas" solid-v1.10.0-alpha.1
ff main stable
release stable
expect_tag "and releases upstream's minor" solid-v1.10.0
if git -C "$origin" tag | grep -qx 'v1.10.0\|v1.9.1\|v2.0.0'; then
  echo "not ok - the release made a v* tag: $(git -C "$origin" tag | tr '\n' ' ')"
  failed=$((failed + 1))
else
  echo "ok - upstream's v* tags are left alone"
  passed=$((passed + 1))
fi
unset TAG_FORMAT

echo "# a pnpm workspace that releases two packages in lockstep"
command -v pnpm >/dev/null || { echo "not ok - the workspace scenario needs pnpm on PATH"; exit 1; }
# The real publish plugin, packing tarballs instead of publishing. markers
# depends on utils through the workspace protocol. pnpm 12 names the tarball
# by its absolute path, so the plugin leaves it in the clone's root whatever
# its tarballDir says.
origin=$work/workspace.git
dev=$work/workspace
git init --quiet --bare "$origin"
git clone --quiet "$origin" "$dev" 2>/dev/null
(
  cd "$dev"
  git switch --quiet -c main
  mkdir -p packages/utils packages/markers
  printf 'packages:\n  - packages/*\n' >pnpm-workspace.yaml
  echo '{ "name": "workspace", "private": true }' >package.json
  echo '{ "name": "@test/utils", "version": "0.0.0-development" }' >packages/utils/package.json
  echo '{ "name": "@test/markers", "version": "0.0.0-development", "dependencies": { "@test/utils": "workspace:*" } }' \
    >packages/markers/package.json
  git add -A
  git commit --quiet -m "feat: base"
  git push --quiet origin main main:stable
)
export PKG_ROOTS=$'packages/utils\npackages/markers' PACK=1
# expect_packed <description> <version>: both tarballs at the version, and
# markers' dependency on utils published as that version.
expect_packed() {
  local manifests
  manifests=$(for t in "$dev"/*.tgz; do tar -xOzf "$t" package/package.json; echo; done 2>/dev/null |
    jq -sc 'map({name, version, utils: .dependencies["@test/utils"]}) | sort_by(.name)')
  local want
  want=$(jq -nc --arg v "$2" '[{name: "@test/markers", version: $v, utils: $v}, {name: "@test/utils", version: $v, utils: null}]')
  if [[ $manifests == "$want" ]]; then
    echo "ok - $1"
    passed=$((passed + 1))
  else
    echo "not ok - $1: packed ${manifests:-nothing}"
    cat "$work/last.log"
    failed=$((failed + 1))
  fi
  clean
}
# clean: the clone without the last release's tarballs and version bumps,
# which `commit` would otherwise commit.
clean() {
  git -C "$dev" checkout --quiet -- .
  git -C "$dev" clean --quiet -fdx
}
# pack <branch>: a release from a clean clone, as a fresh CI checkout would
# be, packing both packages into its root.
pack() {
  clean
  release "$1"
}
pack stable
expect_tag "stable makes the first release" v1.0.0
expect_packed "it packs both packages at 1.0.0" 1.0.0
commit main "feat: markers"
pack main
expect_tag "a feature on main is an alpha" v1.1.0-alpha.1
expect_packed "both packages pack at the alpha, with utils at the same version" 1.1.0-alpha.1
ff main stable
pack stable
expect_tag "promoting releases the minor" v1.1.0
expect_packed "both packages pack at the minor" 1.1.0
unset PKG_ROOTS PACK

echo
echo "$passed passed, $failed failed"
[[ $failed -eq 0 ]]
