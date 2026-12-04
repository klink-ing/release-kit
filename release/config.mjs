/**
 * The semantic-release config every repo on the kit releases with, passed by
 * the release action as `--extends`. Plugins resolve from the kit's own
 * node_modules, so a repo installs none of them.
 *
 * - The integration branch (RELEASE_INTEGRATION_BRANCH, default `main`)
 *   publishes `x.y.z-alpha.n` to `@alpha`.
 * - `beta` publishes `x.y.z-beta.n` to `@beta`. semantic-release ignores it
 *   until the branch exists.
 * - `stable` publishes to `@latest`.
 *
 * RELEASE_PKG_ROOT is the published package's directory, relative to the repo
 * root (default `.`).
 *
 * RELEASE_TAG_FORMAT names the tags (default `v${version}`); see tags.mjs.
 */
import { fileURLToPath } from "node:url";
import { BETA, STABLE, integrationBranch } from "./branches.mjs";
import { tagFormat } from "./tags.mjs";

const integration = integrationBranch();

export default {
  branches: [
    STABLE,
    { name: BETA, prerelease: true, channel: BETA },
    { name: integration, prerelease: "alpha", channel: "alpha" },
  ],
  tagFormat: tagFormat(),
  plugins: [
    ["@semantic-release/commit-analyzer", { preset: "conventionalcommits" }],
    fileURLToPath(new URL("./notes.mjs", import.meta.url)),
    [
      "@anolilab/semantic-release-pnpm",
      { pkgRoot: process.env.RELEASE_PKG_ROOT || ".", npmPublish: true },
    ],
    // The release action's report step opens an issue when a release fails,
    // so the plugin's own failure issue would be a duplicate.
    ["@semantic-release/github", { failCommentCondition: false }],
  ],
};
