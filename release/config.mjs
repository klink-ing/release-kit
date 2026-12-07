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
 * RELEASE_PKG_ROOT or RELEASE_PKG_ROOTS name the published packages'
 * directories; see packages.mjs.
 *
 * RELEASE_TAG_FORMAT names the tags (default `v${version}`); see tags.mjs.
 */
import { fileURLToPath } from "node:url";
import { BETA, STABLE, integrationBranch } from "./branches.mjs";
import { packageRoots } from "./packages.mjs";
import { tagFormat } from "./tags.mjs";

/** The config for the repo's env. Throws on a tag format or package roots it can't use. */
export function releaseConfig(env = process.env) {
  const integration = integrationBranch(env);
  return {
    branches: [
      STABLE,
      { name: BETA, prerelease: true, channel: BETA },
      { name: integration, prerelease: "alpha", channel: "alpha" },
    ],
    tagFormat: tagFormat(env),
    plugins: [
      ["@semantic-release/commit-analyzer", { preset: "conventionalcommits" }],
      fileURLToPath(new URL("./notes.mjs", import.meta.url)),
      ...packageRoots(env).map((pkgRoot) => [
        "@anolilab/semantic-release-pnpm",
        { pkgRoot, npmPublish: true },
      ]),
      // The release action's report step opens an issue when a release fails,
      // so the plugin's own failure issue would be a duplicate.
      ["@semantic-release/github", { failCommentCondition: false }],
    ],
  };
}

export default releaseConfig();
