/**
 * semantic-release plugin that writes the release notes, in place of
 * @semantic-release/release-notes-generator.
 *
 * A stable release made by promoting the integration branch or beta into
 * stable publishes the promotion PR's `## Release notes` as written. Someone
 * wrote them by hand, against the last stable release (see the kit's README),
 * so a feature built over several PRs reads as one change, and what only
 * mattered while building it is left out.
 *
 * Every other release (alpha and beta, or a hotfix straight into stable) is
 * generated: one line per feature, fix and performance change since the last
 * release on that branch, breaking changes first. A line is the PR's
 * `## Release note`, read from the PR as it is now so it can be fixed after
 * merging; failing that, the note in its squashed commit; failing that, its
 * title. "None" leaves a PR out, and so do chores, docs, CI and the bot's
 * merges.
 */
import { BETA, STABLE, integrationBranch } from "./branches.mjs";

/** The label that lands a promotion; see actions/promote. */
const PROMOTE_LABEL = "promote";
import {
  SECTIONS,
  extractReleaseNote,
  extractReleaseNotes,
  isNone,
  normalizeNote,
  parseCommit,
} from "./release-note.mjs";

/** `owner/repo` on GitHub, from Actions' environment or the repository URL. */
export function repoSlug(repositoryUrl, env = process.env) {
  if (env.GITHUB_REPOSITORY) return env.GITHUB_REPOSITORY;
  const match = /github\.com[/:]([^/]+)\/([^/]+?)(?:\.git)?\/?$/.exec(repositoryUrl ?? "");
  return match ? `${match[1]}/${match[2]}` : null;
}

/** GET a GitHub API path as JSON; throws on an HTTP error. */
async function getJson(path, token) {
  const response = await fetch(`https://api.github.com/${path}`, {
    headers: { authorization: `Bearer ${token}`, accept: "application/vnd.github+json" },
  });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

/**
 * The promotion PR whose fast-forward made a stable release of `sha`, from a
 * list of PRs into stable, newest first (as GitHub's API lists them): the
 * first whose head is the integration branch or beta and whose head commit is
 * `sha`. A promotion leaves no merge commit, so this is how the release finds
 * its PR. A hotfix matches none.
 *
 * When the head moved on after the `promote` label was added, the bot lands
 * the labeled commit, which is then behind the PR's head. So a PR with the
 * label whose head contains `sha` (`contains(sha, headSha)`, which asks
 * GitHub) matches too.
 */
export async function pickPromotion(
  pulls,
  sha,
  integration = integrationBranch(),
  contains = async () => false,
) {
  for (const pull of pulls) {
    if (pull.base?.ref !== STABLE || ![integration, BETA].includes(pull.head?.ref)) continue;
    if (pull.head?.sha === sha) return pull.number;
    const labeled = (pull.labels ?? []).some((label) => label.name === PROMOTE_LABEL);
    if (labeled && (await contains(sha, pull.head?.sha))) return pull.number;
  }
  return null;
}

/**
 * A function that finds the promotion PR for a released commit, or resolves
 * to null when there's none or GitHub can't be read. It looks at the newest
 * PRs into stable, open ones too: GitHub marks a PR merged a moment after the
 * fast-forward that releases it.
 */
export function promotionFinder({ slug, token, integration, logger = console }) {
  return async (sha) => {
    if (!slug || !token) return null;
    try {
      const pulls = await getJson(
        `repos/${slug}/pulls?state=all&base=${STABLE}&sort=updated&direction=desc&per_page=30`,
        token,
      );
      const contains = async (commit, head) =>
        (await getJson(`repos/${slug}/compare/${commit}...${head}?per_page=1`, token)).status ===
        "ahead";
      return await pickPromotion(pulls, sha, integration, contains);
    } catch (error) {
      logger.warn(`Couldn't look up the promotion PR for ${sha}: ${error.message}`);
      return null;
    }
  };
}

/**
 * A function that fetches a PR's body from GitHub, once per PR. It resolves to
 * null when it can't, so a GitHub outage costs a note, never the release.
 */
export function prBodyFetcher({ slug, token, logger = console }) {
  const bodies = new Map();
  return (number) => {
    if (!slug || !token) return Promise.resolve(null);
    if (!bodies.has(number)) {
      bodies.set(
        number,
        getJson(`repos/${slug}/pulls/${number}`, token)
          .then((pr) => pr.body ?? "")
          .catch((error) => {
            logger.warn(`Couldn't read PR #${number}: ${error.message}`);
            return null;
          }),
      );
    }
    return bodies.get(number);
  };
}

/** The title line: the version, linked to the comparison with the last release. */
export function releaseTitle({ version, previousTag, tag, date, slug }) {
  return slug && previousTag
    ? `## [${version}](https://github.com/${slug}/compare/${previousTag}...${tag}) (${date})`
    : `## ${version} (${date})`;
}

/**
 * Generated notes for `commits` (`{ message, hash }`, as git log lists them):
 * the `###` sections, joined, or "" when no commit makes a line.
 */
export async function generateSections({ commits, fetchPrBody, slug }) {
  const repoUrl = slug ? `https://github.com/${slug}` : null;
  const breaking = [];
  const sections = new Map(SECTIONS.map(([type]) => [type, []]));

  const listed = [];
  for (const { message, hash } of commits) {
    const commit = parseCommit(message);
    const list = commit.breaking ? breaking : sections.get(commit.type);
    if (list) listed.push({ hash, commit, list });
  }
  // Read the PRs all at once rather than one after another.
  const prBodies = await Promise.all(
    listed.map(({ commit }) => (commit.pr ? fetchPrBody(commit.pr) : null)),
  );

  for (const [i, { hash, commit, list }] of listed.entries()) {
    let note = extractReleaseNote(prBodies[i]) || extractReleaseNote(commit.body);
    if (note && isNone(note)) {
      if (!commit.breaking) continue;
      note = null;
    }

    const link = commit.pr
      ? `[#${commit.pr}](${repoUrl}/pull/${commit.pr})`
      : `[${hash.slice(0, 7)}](${repoUrl}/commit/${hash})`;
    list.push(`- ${normalizeNote(note || commit.subject)}${repoUrl ? ` (${link})` : ""}`);
  }

  const blocks = [];
  if (breaking.length) blocks.push(`### Breaking changes\n\n${breaking.join("\n")}`);
  for (const [type, heading] of SECTIONS) {
    const lines = sections.get(type);
    if (lines.length) blocks.push(`### ${heading}\n\n${lines.join("\n")}`);
  }
  return blocks.join("\n\n");
}

/**
 * The release notes. On a stable release made by a promotion PR (`promotion`,
 * from promotionFinder) whose `## Release notes` are written, those;
 * otherwise generated ones. Returns the Markdown, whether it was `written`,
 * and the promotion PR, if any.
 */
export async function renderNotes({
  stable,
  promotion = null,
  commits,
  fetchPrBody,
  slug,
  ...release
}) {
  const title = releaseTitle({ slug, ...release });
  if (stable && promotion) {
    const written = extractReleaseNotes(await fetchPrBody(promotion));
    if (written && !isNone(written))
      return { markdown: `${title}\n\n${written}\n`, written: true, promotion };
  }
  const sections = await generateSections({ commits, fetchPrBody, slug });
  return {
    markdown: `${title}\n\n${sections || "No user-facing changes."}\n`,
    written: false,
    promotion: stable ? promotion : null,
  };
}

/** semantic-release's generateNotes step. */
export async function generateNotes(_pluginConfig, context) {
  const { branch, commits, lastRelease, nextRelease, options, env, logger } = context;
  const slug = repoSlug(options.repositoryUrl, env);
  const token = env.GITHUB_TOKEN || env.GH_TOKEN;
  const stable = branch.type !== "prerelease";
  const integration = integrationBranch(env);
  const { markdown, written, promotion } = await renderNotes({
    stable,
    promotion: stable
      ? await promotionFinder({ slug, token, integration, logger })(nextRelease.gitHead)
      : null,
    version: nextRelease.version,
    previousTag: lastRelease?.gitTag,
    tag: nextRelease.gitTag,
    date: new Date().toISOString().slice(0, 10),
    slug,
    commits: commits.map(({ message, hash }) => ({ message, hash })),
    fetchPrBody: prBodyFetcher({ slug, token, logger }),
  });
  if (written) {
    logger.log(`Release notes written on #${promotion}.`);
  } else if (promotion) {
    logger.warn(
      `#${promotion}'s "## Release notes" are missing or couldn't be read, so they're generated instead.`,
    );
  }
  return markdown;
}
