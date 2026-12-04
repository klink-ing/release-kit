# 1. Fast-forward release ladder shipped as composite actions

Date: 2026-12-03

## Status

Accepted

## Context

Three packages release with semantic-release and need the same thing: prereleases for testers on every merge, and stable releases only when someone decides, with notes written for people upgrading.

- **colander** published prereleases from `main` with an inert `stable` placeholder branch. A missing `channel` put them on the `@main` dist-tag, not `@alpha`.
- **squircle** published `latest` from `main`, with `alpha` and `beta` prerelease branches. Promotions were merge commits made by a bot, because the repo only allows squash merges and a squash would cut the tags off from the branch below. Each release's merge commit then had to be merged back down into `beta` and `alpha` so they could reach its tag. That needed a sync job, conflict issues, `sync/*` branches and a guard keeping the merge button shut. Nothing in squircle's history weighed this against fast-forwarding; it followed from the merge recipe in semantic-release's docs once `main` was the `latest` branch. In practice `beta` was never used.
- **base-ui-solid** hasn't published yet.

## Decision

**One ladder in every repo:** the integration branch (`main`, or `master` in base-ui-solid) publishes `@alpha`, `beta` publishes `@beta`, `stable` publishes `@latest`. Feature PRs go into the integration branch.

**Promotions fast-forward.** A promotion PR (up the ladder, beta optional) is landed by the `promote` label, and the bot pushes the PR's head, as it was when the label was added, to the target. The target is then exactly the commit that was tested. If the head moves on while the bot waits for checks, the labeled commit still lands, and the bot closes the PR: GitHub won't mark it merged, and the newer commits get a promotion (and stable notes) of their own. Its release tag sits on a commit every lower branch already has, so the sync after a normal promotion is a no-op.

**Hotfixes are the exception path.** A PR straight into `stable` or `beta` releases immediately. After every release on those branches, the sync merges the released commit into each lower branch that lacks it. That is squircle's sync, now doing work only after a hotfix. Promotions refuse to fast-forward while a sync is pending.

**The release notes system comes from squircle:** a per-PR `## Release note` for prereleases and hand-written `## Release notes` on the stable promotion PR, with a preview check. A fast-forward leaves no merge commit, so the notes plugin finds the promotion PR through the API: the PR into `stable` from the integration branch or `beta` whose head is the released commit.

**The kit ships as composite actions, not reusable workflows.** Each repo keeps thin workflow files that own the triggers, permissions, environment and concurrency, and call `klink-ing/release-kit/actions/<name>@<sha>`. A reusable workflow can't find its own files: `actions/checkout` and the `github` context point at the caller, and the only way to learn the called workflow's commit is to decode `job_workflow_sha` from an OIDC token. With composite actions the kit's files arrive at the pinned commit, `environment: branch-bot` is declared by the repo's own job, and npm's trusted publisher is the repo's own `release.yml`.

**The bot is a GitHub App, not deploy keys.** One app, made installable on any account so it can serve both `klink-ing` and `dogmar`. It is the only bypass actor on "Require PR". Its key lives only in a `branch-bot` environment limited to the release branches, and each run mints a token for one repo. A push with `GITHUB_TOKEN` wouldn't trigger the release workflow, which is why the bot needs its own credential. The existing app colander uses for generated files keeps its key in repository secrets, readable from any same-repo PR workflow, so it isn't used.

**semantic-release 26 from the start, on Node 26 only where it runs.** The kit locks semantic-release and its plugins, so upgrading them is one kit release. The release action runs semantic-release on Node 26 and puts the repo's Node back first on PATH, so `pnpm publish` and its lifecycle scripts run on the repo's toolchain.

**Maintenance branches for old majors are left out** until one is needed.

## Consequences

- Promotions can't diverge: a branch only ever moves to a commit that was tested on the branch below.
- A hotfix makes the next promotion wait for its sync. A conflicting sync needs a person.
- Fixing a beta without taking newer integration-branch work means a hotfix into `beta`, which then syncs down like any other.
- Each repo carries about five small workflow files. `scripts/scaffold.sh` rewrites the kit-owned ones; `release.yml` keeps the repo's own build steps.
- The kit is public, and each repo pins it by commit SHA, which Dependabot bumps.
- `test/ladder.test.sh` runs the real semantic-release through promotions to beta and stable, a hotfix with its sync, and a promotion that skips beta, and checks every tag.
