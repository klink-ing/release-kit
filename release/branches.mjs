/**
 * The release ladder, shared by every module here.
 *
 * - The integration branch (`main`, or whatever RELEASE_INTEGRATION_BRANCH
 *   names) takes every feature PR and publishes `x.y.z-alpha.n` to `@alpha`.
 * - `beta` publishes `x.y.z-beta.n` to `@beta`. Optional: a repo that never
 *   promotes into it can leave it out.
 * - `stable` publishes to `@latest`.
 *
 * A promotion fast-forwards a branch up the ladder, so each one is always an
 * ancestor of the one below it (except right after a hotfix, until the sync
 * brings it back down).
 */

export const BETA = "beta";
export const STABLE = "stable";

/** The integration branch's name, from RELEASE_INTEGRATION_BRANCH or `main`. */
export function integrationBranch(env = process.env) {
  return env.RELEASE_INTEGRATION_BRANCH || "main";
}

/** The ladder from the bottom up: integration, beta, stable. */
export function ladder(integration = integrationBranch()) {
  return [integration, BETA, STABLE];
}

/** Whether a branch is on the ladder. */
export function isReleaseBranch(name, integration = integrationBranch()) {
  return ladder(integration).includes(name);
}

/**
 * Whether head → base is a promotion: up the ladder, possibly skipping beta.
 * A promotion is a fast-forward and needs no merge commit.
 */
export function isPromotion({ headRef, baseRef }, integration = integrationBranch()) {
  const rungs = ladder(integration);
  const from = rungs.indexOf(headRef);
  const to = rungs.indexOf(baseRef);
  return from !== -1 && to !== -1 && from < to;
}

/** Whether head → base is a promotion into stable, which makes a stable release. */
export function isStablePromotion(refs, integration = integrationBranch()) {
  return refs.baseRef === STABLE && isPromotion(refs, integration);
}

/**
 * Whether head → base brings a release back down the ladder (a sync), or a
 * hand-resolved `sync/*` branch into a branch below stable.
 */
export function isSync({ headRef, baseRef }, integration = integrationBranch()) {
  const rungs = ladder(integration);
  const to = rungs.indexOf(baseRef);
  if (to === -1) return false;
  if (headRef.startsWith("sync/")) return baseRef !== STABLE;
  const from = rungs.indexOf(headRef);
  return from !== -1 && from > to;
}

/** Whether a PR's head is a release branch or a sync/* branch: the bot merges these, never the button. */
export function isBotMerged(headRef, integration = integrationBranch()) {
  return isReleaseBranch(headRef, integration) || headRef.startsWith("sync/");
}

/**
 * Whether a PR into this branch is a hotfix: it skips the integration branch
 * and is released to testers or users as soon as it merges, so a feature, fix
 * or performance PR into it needs a written release note.
 */
export function isHotfixTarget(baseRef) {
  return baseRef === STABLE || baseRef === BETA;
}

/**
 * How a repo's versions move. `semver` (the default): every PR's title type
 * decides. `follow-upstream`: the package ports another project and keeps its
 * major.minor, owning only the patch (the way `@types/*` packages do), so
 * minor and major releases come only from `sync/*` PRs, which bring an
 * upstream release in. Read from RELEASE_VERSION_POLICY.
 */
export const VERSION_POLICIES = ["semver", "follow-upstream"];

export function versionPolicy(env = process.env) {
  const policy = env.RELEASE_VERSION_POLICY || "semver";
  if (!VERSION_POLICIES.includes(policy)) {
    throw new Error(
      `RELEASE_VERSION_POLICY must be one of ${VERSION_POLICIES.join(", ")}; got "${policy}".`,
    );
  }
  return policy;
}
