# release-kit

The release strategy shared by `@klinking/colander`, `@klinking/squircle` and `base-ui-solid`: a ladder of three branches, promoted by fast-forward, published by semantic-release. The kit ships it as composite actions, so each repo keeps a few thin workflow files and pins the kit by commit.

Why it works this way, and what was considered instead: [ADR 0001](docs/adr/0001-fast-forward-release-ladder.md).

## The ladder

| Branch | Publishes | Moves when |
|---|---|---|
| The integration branch (`main`, or `master`) | `x.y.z-alpha.n` to `@alpha` | Every PR merges into it; every `feat`, `fix` or `perf` releases |
| `beta` (optional) | `x.y.z-beta.n` to `@beta` | You promote into it, or merge a hotfix into it |
| `stable` | `x.y.z` to `@latest` | You promote into it, or merge a hotfix into it |

- **Promoting** is a PR from a lower branch into a higher one (integration → beta, integration → stable, or beta → stable) with the `promote` label. Once its checks pass, the bot fast-forwards the higher branch to the commit the PR's head was on when the label was added. If the lower branch moves on meanwhile, the newer commits stay out, and the bot closes the PR so they get a promotion of their own. The release it triggers is tagged on a commit every branch below already has, so the sync that follows has nothing to merge.
- **A branch that predates the kit** has no `promote.yml`, and the label runs the base branch's copy, so it does nothing there. Run the workflow by hand from the integration branch instead: `gh workflow run promote.yml --ref main -f pr=<number>`.
- **Skipping beta** is fine: promote the integration branch straight into stable. `beta` stays an ancestor and can be promoted into again later. A repo that never uses beta doesn't need the branch at all.
- **Hotfixes** are ordinary PRs into `stable` or `beta`. They squash-merge and release straight away. After any release on stable or beta, the release workflow merges the released commit into each branch below that lacks it. Until that sync lands, promotions into the hotfixed branch refuse to fast-forward. A conflicting sync opens an issue explaining how to resolve it on a `sync/*` branch.

## Actions

| Action | What it does |
|---|---|
| `actions/release` | Runs semantic-release 26 on Node 26 with the kit's config and locked plugins, publishing the package at `pkg-root`, or every package listed in `pkg-roots`. The repo's own Node stays first on PATH for `pnpm publish` and its lifecycle scripts. |
| `actions/sync` | After a release on stable or beta, merges or fast-forwards the released commit into the branches below that lack it. |
| `actions/report-failure` | Opens an issue (or comments on the open one) when a release or sync fails. |
| `actions/promote` | Waits for the PR's checks, then lands a promotion (fast-forward only) or a sync (fast-forward or merge). Runs on the `promote` label, or by hand with the PR's number. |
| `actions/promote-report` | Removes the label and says on the PR why a promotion failed. |
| `actions/promotion-guard` | Fails on PRs whose head is a release or `sync/*` branch, so the squash-only merge button stays shut on them. |
| `actions/check-pr` | Checks the PR title (Conventional Commits) and its `## Release note`. |
| `actions/notes-preview` | Comments the version and notes a promotion would publish, and fails a stable promotion without hand-written notes. |

`release/config.mjs` is the semantic-release config: `stable` → `@latest`, `beta` → `@beta`, the integration branch → `@alpha`. Plugins: `commit-analyzer` (conventionalcommits), the kit's own notes plugin (`release/notes.mjs`), `@anolilab/semantic-release-pnpm` and `@semantic-release/github`. A repo installs none of them and keeps no `release.config.*` of its own.

## Setting up a repo

`scripts/setup-wizard.sh <owner/repo> [integration branch]` walks through steps 1 to 3, the post-merge steps for the guard check and docs site, creates `stable` (step 3), and sets up npm (step 5): it publishes and deprecates the placeholder and checks the trusted publisher's permissions. It checks each step against GitHub and npm first and skips the ones already done, so it can be run again after merging. It checks the PR rules and the guard check on each release branch, as GitHub applies them, and offers to add a branch they miss to the ruleset. It remembers the app's IDs and the path to its private key (not the key), and finds a key in `~/Downloads` by itself. `--check` prints what's done and exits; `--redo` runs every step.

1. **The release app:** one GitHub App, set to be installable on any account and installed on every repo that uses the kit. Repository permissions: Contents and Workflows read and write (it pushes release branches, and promoted commits can change workflow files); Metadata read. It needs no webhook. Everything else the workflows do uses `GITHUB_TOKEN`.
2. **The `branch-bot` environment** in each repo: deployment branches limited to the integration branch, `beta` and `stable`; variable `RELEASE_BOT_CLIENT_ID` (the app's client ID); secret `RELEASE_BOT_PRIVATE_KEY` (a private key for the app). Only jobs in this environment can read the key, and only from those branches.
3. **Rulesets and `stable`.** "Require PR" covers the integration branch, `beta` and `stable`, with the release app as its only bypass actor. Require the `promotion-guard` check once all three branches have the workflow. Branch-name rulesets need the three release branches exempt.

   `stable` has to exist before the first release, even an alpha: it's the config's only non-prerelease branch, and without it every run fails with `ERELEASEBRANCHES`. Start it at the newest stable release tag, or at the integration branch's first commit if there isn't one, never at the tip, which would release everything there to `@latest` at once. The PR ruleset refuses to create it, so the wizard creates it as the release app.
4. **Repo settings:** squash merging only (no merge commits or rebase), auto-merge on.
5. **Publishing.** On npm, the package's trusted publisher is the repo's own `.github/workflows/release.yml`. npm checks the calling workflow's file name, which stays the same when the publish runs in a kit action. A repo that publishes several packages sets this up for each one.

   - npm only lets you add a trusted publisher to a package that exists. For a new package, publish a placeholder by hand first, below any version the kit will make, then deprecate it:

     ```sh
     npm version 0.0.0-alpha.0 --no-git-tag-version
     npm publish --tag alpha --access public
     npm deprecate <package>@0.0.0-alpha.0 "Placeholder to set up trusted publishing."
     ```

     npm points `@latest` at it too; that moves at the first promotion into `stable`. npm may also add a `0.0.0-stage` version of its own; deprecate it the same way.

     These commands need a live `npm login` session; the browser prompts npm shows on top of one are its two-factor check, not a sign-in. Without a session, `npm trust list` fails with E401 and `npm deprecate` with a misleading 404. `npm deprecate` also fails with E422 when the version is already deprecated; check with `npm view <package>@<version> deprecated`.
   - The trusted publisher must allow `npm publish`, not only staged publishing: the kit publishes with `pnpm publish`. Set it up, then check that `permissions` includes `createPackage` (publish), not only `createStagedPackage`. Leave "Allow `npm dist-tag`" off, as npm recommends: a promotion publishes a new version under `@beta` or `@latest` rather than moving a tag, so publishing is all the kit needs:

     ```sh
     npm trust github <package> --repo <owner/repo> --file release.yml --allow-publish
     npm trust list <package> --json
     ```

   To publish to GitHub Packages instead:
   - Scaffold with `--registry github`. `release.yml` then gives the job `packages: write` in place of `id-token: write`, and passes the job's `GITHUB_TOKEN` to the release action as `registry-token`.
   - Set `publishConfig.registry` to `https://npm.pkg.github.com` in the package's `package.json`. The package's scope must be the repo owner's name.
   - If a package was first published from outside this repo's workflows (by hand, with a personal token), open the package's settings on GitHub, and under "Manage Actions access" give this repo the Write role. Without it, the job's token can't publish new versions. Do this for each package that was.
   - Anyone installing from GitHub Packages needs a token with `read:packages`, even for a public package.
6. **The workflows.** From a kit checkout:

   ```sh
   scripts/scaffold.sh ../my-repo --integration main --pkg-root package
   ```

   It writes `promote.yml`, `promotion-guard.yml`, `pr-checks.yml` and `release-notes.yml`, which belong to the kit and are overwritten each time. If `release.yml` and `.github/pull_request_template.md` are missing, it writes them too. Fill in the marked toolchain-and-build block in `release.yml`; on later runs the scaffold only repins it. CI must run on PRs into all three release branches, because the promote bot waits for it.

   Other options:

   - `--pkg-root <dir>`: the package to publish (default `.`). Give it more than once to publish several packages from one repo: see [Publishing several packages](#publishing-several-packages).
   - `--ci-workflow <path>`: the CI workflow the promote bot waits for (default `.github/workflows/ci.yml`).
   - `--tag-format <format>`: the release tags, a prefix followed by `${version}` (default `v${version}`). A repo that already holds another project's `v*` tags, like a fork, needs a prefix of its own, or semantic-release reads those tags as its own releases. Only a newly written `release.yml` gets it; on a repo already on the kit, set `tag-format` in `release.yml` by hand.
   - `--version-policy follow-upstream`: see [Following an upstream's versions](#following-an-upstreams-versions).
   - `--registry github`: publish to GitHub Packages (step 5). Like `--tag-format`, it only changes a newly written `release.yml`.
7. **Dependabot** bumps the pins when the repo has a `github-actions` entry, and updates the `# vX.Y.Z` comment beside each one. Group the kit's actions so they move together:

   ```yaml
   - package-ecosystem: github-actions
     directory: /
     schedule:
       interval: weekly
     groups:
       release-kit:
         patterns: ["klink-ing/release-kit*"]
   ```
8. **Existing prerelease tags.** semantic-release counts a prerelease tag as the integration branch's last release only if the tag's git note (`refs/notes/semantic-release-<tag>`) lists the `alpha` channel. If the repo's prereleases were published on another channel, the first release tries to recreate an existing tag and fails. Add `alpha` to each prerelease tag's note before merging:

   ```sh
   git fetch origin 'refs/notes/*:refs/notes/*' --tags
   for t in $(git tag -l 'v*-*'); do
     ref=semantic-release-$t
     git notes --ref=$ref add -f -m "$(git notes --ref=$ref show $t | jq -c '.channels |= (. + ["alpha"] | unique)')" $t
     git push -f origin refs/notes/$ref
   done
   ```

## Writing PRs and release notes

Copy this section into each repo's agent docs (`AGENTS.md` or `CLAUDE.md`). Replace `main` if the integration branch is named differently, and the `v` in the `git describe` command if the repo's tag format has another prefix. It's the source those copies come from.

<!-- agent-rules:start -->
### Pull requests

PRs are squash-merged, so the title becomes the commit subject and the description becomes its body. Both feed the release.

**Title:** [Conventional Commits](https://www.conventionalcommits.org), checked in CI: `type(scope): description`, with `feat`, `fix`, `perf`, `docs`, `chore`, `test`, `ci`, `style` or `revert` (`refactor` and `build` are rejected). The type sets the next version: `feat` is a minor release, `fix` and `perf` a patch, and `!` just before the colon a major (`feat!:`, `feat(pill)!:`). Mark a change `!` only if it breaks something in the last stable release. `docs`, `chore`, `test`, `ci` and `style` don't release. A `feat`, `fix` or `perf` title is also the PR's line in the alpha and beta release notes when it has no release note, so write it to read well there.

**Description:** keep it short: what changed and why, then a test plan. Don't start a line with `BREAKING CHANGE:` unless the PR is one; that line alone makes the next release a major.

### Branches

- Feature work goes into `main` (squash-merged) and is released to `@alpha`.
- `beta` (`@beta`) and `stable` (`@latest`) move by promotion: a PR from `main` into `beta` or `stable`, or from `beta` into `stable`, merged by adding the `promote` label, never the merge button (a required check keeps it shut). The bot waits for the PR's checks, then fast-forwards the target to the commit the head was on when the label was added. If `main` moves on before it lands, the newer commits stay out: the bot closes the PR, and they need a promotion of their own. Merging into `main` before adding the label puts those commits in.
- A promotion publishes to npm, so open one, add the label, or start the workflow only when asked. To open one: `gh pr create --base beta --head main`.
- A target branch created before the repo adopted the kit has no `promote.yml`, and the label does nothing there. Start the run from `main` instead: `gh workflow run promote.yml --ref main -f pr=<number>`.
- There's no releasing an arbitrary commit: a promotion moves the target to where the head was when the label was added. To hold a release candidate while `main` moves on, promote it into `beta`, then promote `beta` into `stable` when it's ready.
- A hotfix is a PR straight into `stable` or `beta`. It releases as soon as it merges, and the release workflow merges it back down. Until that sync lands, promotions into that branch are refused.
- Branch names need a folder (`claude/…`, `fix/…`).

### Release notes

Notes are read from PR descriptions when the release is made, so they can still be fixed after merging.

**Alpha and beta releases, and hotfixes:** generated, one line per `feat`, `fix` and `perf` PR, with breaking changes listed first. The line is the first paragraph of the PR's `## Release note`, or its title without one. Write the note for someone trying the release: what changed and what to use, in one or two sentences (at most 300 characters, no list).

- Into `main`: a note is optional. Write one when the title alone wouldn't tell a tester what changed. `None` leaves the PR out, for changes nobody using the package would notice, like docs sites and demos.
- Into `stable` or `beta` (a hotfix): `feat`, `fix` and `perf` PRs need a note; `None` will do.
- Breaking changes, into any branch: a real note, saying what changed and what to do about it.

**Stable releases:** written by hand on the promotion PR into `stable`, under `## Release notes`, and published as written. If the promotion releases anything, its "Release notes preview" check fails until they're written (`None` doesn't count), and the promote bot won't land it.

Write them against the last stable release, not the last alpha or beta: someone upgrading from it never saw the prereleases in between.

```sh
git describe --tags --abbrev=0 --match='v[0-9]*' --exclude='v*-*' origin/stable
```

- Cover what's new or different since that release: one entry per change a user would notice, however many PRs it took.
- Leave out what only mattered while building it: fixes to bugs no stable release had, and renames or tweaks to options that never shipped. To tell whether something shipped, look at the tag: `git grep <name> <tag>`, `git show <tag>:<path>`.
- Open with a sentence or two on what the release is about, then `### Breaking changes` (with what to do), `### Features` and `### Fixes` as needed, as short bullets. Name the option or export to use; leave how it works to the docs.
- The section ends at the next `##` heading or a `---` line, so put anything else, like a footer, after one.
- The PR's "Release notes preview" comment shows the version, warns when it's a major, lists every change since the last stable release to write from, and shows the notes exactly as they'll be published.
<!-- agent-rules:end -->

## Publishing several packages

A workspace can publish several packages in lockstep: every release publishes all of them at the same version, under one tag and one GitHub release. List their directories under `pkg-roots` in `release.yml`, in place of `pkg-root`:

```yaml
- uses: klink-ing/release-kit/actions/release@<sha>
  with:
    github-token: ${{ secrets.GITHUB_TOKEN }}
    pkg-roots: |
      packages/utils
      packages/markers
```

- **Every package gets every version.** A release publishes each listed package, including ones its commits didn't touch.
- **Order matters for workspace dependencies.** Packages publish in the order listed, so list a package before the packages that depend on it. A `workspace:*` dependency on another listed package publishes as the release's version, so a dependency the packages share has to be listed too, unless it's private and bundled into each package.
- **Each package needs its own registry setup** (step 5): a trusted publisher on npm, or Actions access on GitHub Packages.
- Set `pkg-root` or `pkg-roots`, not both. A release with both fails before it publishes anything.
- The ladder, promotions, PR checks and the notes preview work as they do for one package.

`scaffold.sh` writes `pkg-roots` when given `--pkg-root` more than once.

## Following an upstream's versions

A package that ports another project, like a framework port of a UI library, can keep the upstream's major.minor and own only the patch, the way `@types/*` packages do. `1.9.x` then means "the port of upstream 1.9": the first release after syncing upstream 1.9.0 is `1.9.0`, and the port's own fixes are `1.9.1`, `1.9.2` and so on. Users on `^1.9.0` get every fix, and no version collides with one upstream will publish. The patch numbers don't match upstream's.

Set it up with `--version-policy follow-upstream` (the `version-policy` input of `check-pr`). Then:

- **Only `sync/*` PRs release minors and majors.** The title check refuses `feat` and `!` on any other PR. The port's own changes are `fix` or `perf` (a patch), or a type that doesn't release.
- **A sync brings in one upstream minor at a time,** on a `sync/upstream-<version>` branch, landed with the `promote` label so the upstream merge commit is kept. semantic-release reads the commits it brings in, so make the sync's own commit `feat: sync upstream <version>` (or `feat!:` for an upstream major). Upstream commits that aren't Conventional Commits release nothing. Check that upstream's commits contain no `BREAKING CHANGE:` footer, which would make the sync a major. semantic-release can only move one minor at a time, so skipping an upstream minor needs a tag set by hand.
- **The first release:** tag the commit before it with the version below the one to publish, in the repo's tag format, and push the tag. For a port of upstream 1.9: `git tag solid-v1.8.0 <commit> && git push origin solid-v1.8.0`. The next `feat` releases `1.9.0-alpha.1`, and promoting it releases `1.9.0`.
- **Tags:** a fork holds upstream's `v*` tags, so give the port a tag format of its own (`--tag-format 'solid-v${version}'`).

Add these rules to the repo's agent docs next to the ones below:

```md
### Versions follow upstream

This package keeps upstream's major.minor and owns the patch. Never title a PR `feat` or add `!`: the title check refuses both, except on `sync/*` PRs. Use `fix` or `perf` for a change that should release, or `chore`, `docs`, `test`, `ci` or `style` for one that shouldn't. An upstream sync goes on a `sync/upstream-<version>` branch, one upstream minor at a time, with a `feat: sync upstream <version>` commit, and lands with the `promote` label.
```

## Running the kit's tests

The kit needs Node 26.13 or later (`.node-version`).

```sh
npm ci
npm test              # notes, title and branch rules; promote and sync scenarios
npm run test:ladder   # the real semantic-release, through a whole ladder
```

The kit releases itself from `main` as GitHub releases and `vX.Y.Z` tags, with no npm package. `fix` and `feat` PRs release; a dependency bump is a `fix`, because it changes what repos get.

## Credits

The promotion bot, failure reports and release-note system come from [`klink-ing/squircle`](https://github.com/klink-ing/squircle) (#42, #43, #45).
