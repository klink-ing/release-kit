#!/usr/bin/env bash
# Opens an issue when a release or its sync fails, or comments on the one
# already open, so a failure is never just a red run nobody looks at.
#
# Reads BRANCH, RELEASE and SYNC (the jobs' results), CONFLICTS and FAILED
# (the sync's outputs), RUN_URL, GITHUB_SHA and RELEASE_INTEGRATION_BRANCH;
# gh needs GH_TOKEN and GH_REPO.
set -euo pipefail

body=$(mktemp)

# report <title>: comments on the open issue with that title, or opens one
# with the text in $body.
report() {
  local existing
  existing=$(gh issue list --state open --search "in:title \"$1\"" --limit 100 --json number,title |
    jq -r --arg title "$1" 'map(select(.title == $title))[0].number // empty')
  if [[ -n $existing ]]; then
    gh issue comment "$existing" --body "It happened again: $RUN_URL"
  else
    gh issue create --title "$1" --body-file "$body"
  fi
}

for target in ${CONFLICTS:-}; do
  cat >"$body" <<EOF
Merging \`$BRANCH\` ($GITHUB_SHA) into \`$target\` conflicts, so the release workflow couldn't sync them ([run]($RUN_URL)). Until it's merged, \`$target\` can't reach \`$BRANCH\`'s latest release tag, and \`$BRANCH\` can't be promoted into again.

Merge it by hand on a \`sync/\` branch:

\`\`\`sh
git fetch origin
git switch -c sync/$BRANCH-into-$target origin/$target
git merge origin/$BRANCH   # resolve the conflicts, then commit
git push -u origin sync/$BRANCH-into-$target
\`\`\`

Then open a PR from \`sync/$BRANCH-into-$target\` into \`$target\` and add the \`promote\` label. The bot moves \`$target\` to your merge and deletes the branch; then close this issue.
EOF
  report "Merge $BRANCH into $target by hand"
done

# Anything else: the release failed, or the sync failed some other way.
if [[ ${RELEASE:-} == failure || (${SYNC:-} == failure && (-n ${FAILED:-} || -z ${CONFLICTS:-})) ]]; then
  unreached=""
  if [[ -n ${FAILED:-} ]]; then
    unreached=", couldn't sync into: $FAILED"
  fi
  cat >"$body" <<EOF
The [release workflow]($RUN_URL) failed on \`$BRANCH\` at $GITHUB_SHA (release: ${RELEASE:-skipped}, sync: ${SYNC:-skipped}$unreached).

- **Re-run the failed jobs** from the run page. The sync runs after the release, so re-running the release does both.
- **If the release keeps failing,** the log says why. If semantic-release pushed the tag but npm publishing failed, a re-run won't publish it again; publish that version by hand.
- **If the sync keeps failing,** sync by hand: open a PR from \`$BRANCH\` into the branch it couldn't reach and add the \`promote\` label.
- **If the bot's push was denied,** check the release app: it must be installed on this repo with Contents and Workflows write access, be the "Require PR" ruleset's bypass actor, and have its client ID and private key in the \`branch-bot\` environment (\`RELEASE_BOT_CLIENT_ID\`, \`RELEASE_BOT_PRIVATE_KEY\`).

Close this issue once it's sorted.
EOF
  report "The release workflow failed on $BRANCH"
fi
