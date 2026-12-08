#!/usr/bin/env bash
# Writes the kit's caller workflows into a repo, pinned to one kit commit.
#
# promote.yml, promotion-guard.yml, pr-checks.yml and release-notes.yml are
# the kit's and are overwritten: re-run this to update their triggers and
# permissions. release.yml and the PR template are written only when missing,
# since each repo edits them (its toolchain and build, its wording).
#
# Usage: scaffold.sh <repo dir> [--integration <branch>] [--pkg-root <dir>]
#                    [--tag-format <format>] [--ci-workflow <path>]
#                    [--version-policy semver|follow-upstream]
#                    [--registry npm|github] [--ref <kit commit>]
# Defaults: --integration main, --pkg-root ., --tag-format 'v${version}',
# --ci-workflow .github/workflows/ci.yml, --version-policy semver,
# --registry npm, --ref this checkout's HEAD.
#
# --pkg-root may be given more than once, to publish several packages in
# lockstep: release.yml then lists them under pkg-roots, in the order given.
#
# --pkg-root, --tag-format and --registry only reach release.yml when the
# scaffold writes it; on a repo already on the kit, change release.yml by hand.
set -euo pipefail

kit=$(cd "$(dirname "$0")/.." && pwd)
repo=${1:?Usage: scaffold.sh <repo dir> [--integration <branch>] [--pkg-root <dir>] [--tag-format <format>] [--ci-workflow <path>] [--version-policy semver|follow-upstream] [--registry npm|github] [--ref <kit commit>]}
shift
integration=main
pkg_roots=()
tag_format='v${version}'
ci_workflow=.github/workflows/ci.yml
version_policy=semver
registry=npm
ref=$(git -C "$kit" rev-parse HEAD)
while (($#)); do
  case $1 in
    --integration) integration=$2 ;;
    --pkg-root) pkg_roots+=("$2") ;;
    --tag-format) tag_format=$2 ;;
    --ci-workflow) ci_workflow=$2 ;;
    --version-policy) version_policy=$2 ;;
    --registry) registry=$2 ;;
    --ref) ref=$(git -C "$kit" rev-parse "$2^{commit}") ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
  shift 2
done
if [[ $tag_format != *'${version}' || $tag_format == *'${version}'*'${version}' ]]; then
  echo "--tag-format must be a prefix followed by \${version}, like 'solid-v\${version}'." >&2
  exit 2
fi
case $version_policy in
  semver | follow-upstream) ;;
  *)
    echo "--version-policy must be semver or follow-upstream." >&2
    exit 2
    ;;
esac
# Template lines marked `# __NPM__` or `# __GITHUB_PACKAGES__` are kept, without
# the marker, for that registry and dropped for the other.
case $registry in
  npm) keep=__NPM__ drop=__GITHUB_PACKAGES__ ;;
  github) keep=__GITHUB_PACKAGES__ drop=__NPM__ ;;
  *)
    echo "--registry must be npm or github." >&2
    exit 2
    ;;
esac
version=$(git -C "$kit" describe --tags --exact-match "$ref" 2>/dev/null || echo "${ref:0:7}")

((${#pkg_roots[@]})) || pkg_roots=(.)

render() { # render <template> <destination>
  # Several package roots replace the pkg-root line with a pkg-roots block.
  PKG_ROOTS=$(printf '%s\n' "${pkg_roots[@]}") awk '
    BEGIN { n = split(ENVIRON["PKG_ROOTS"], list, "\n") }
    n > 1 && /^ *pkg-root: __PKG_ROOT__$/ {
      indent = substr($0, 1, index($0, "pkg-root:") - 1)
      print indent "pkg-roots: |"
      for (i = 1; i <= n; i++) print indent "  " list[i]
      next
    }
    { print }
  ' "$1" | sed -e "/ # $drop\$/d" -e "s| # $keep\$||" \
    -e "s|__KIT_SHA__|$ref|g" -e "s|__KIT_VERSION__|$version|g" \
    -e "s|__INTEGRATION__|$integration|g" -e "s|__PKG_ROOT__|${pkg_roots[0]}|g" \
    -e "s|__TAG_FORMAT__|$tag_format|g" -e "s|__CI_WORKFLOW__|$ci_workflow|g" \
    -e "s|__VERSION_POLICY__|$version_policy|g" >"$2"
  if grep -q '__[A-Z_]*__' "$2"; then
    echo "Left a placeholder in $2" >&2
    exit 1
  fi
  echo "Wrote ${2#"$repo"/}"
}

mkdir -p "$repo/.github/workflows"
for name in promote promotion-guard pr-checks release-notes; do
  render "$kit/templates/workflows/$name.yml" "$repo/.github/workflows/$name.yml"
done
if [[ -e $repo/.github/workflows/release.yml ]] && grep -q 'release-kit/actions/release@' "$repo/.github/workflows/release.yml"; then
  # Already on the kit: move its pins to this ref, keep everything else.
  sed -i.bak -E "s|(klink-ing/release-kit/actions/[a-z-]+)@[0-9a-f]{40}( # .*)?$|\1@$ref # $version|" \
    "$repo/.github/workflows/release.yml"
  rm "$repo/.github/workflows/release.yml.bak"
  echo "Repinned .github/workflows/release.yml"
else
  [[ -e $repo/.github/workflows/release.yml ]] && echo "Replacing release.yml, which wasn't on the kit: move its build steps into the marked block."
  render "$kit/templates/workflows/release.yml" "$repo/.github/workflows/release.yml"
fi
if [[ ! -e $repo/.github/pull_request_template.md ]]; then
  render "$kit/templates/pull_request_template.md" "$repo/.github/pull_request_template.md"
fi
