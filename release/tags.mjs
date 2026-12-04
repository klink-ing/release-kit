/**
 * Release tags. A repo names its tags with RELEASE_TAG_FORMAT, a
 * semantic-release `tagFormat` (default `v${version}`). Only a prefix is
 * supported: `${version}` must end the format. A repo that holds another
 * project's `v*` tags, like a fork, gives its own package a prefix of its own
 * (`solid-v${version}`) so semantic-release never reads those as its releases.
 */

export const DEFAULT_TAG_FORMAT = "v${version}";
const VERSION = "${version}";

/** The tag format, from RELEASE_TAG_FORMAT or the default. Throws on one it can't use. */
export function tagFormat(env = process.env) {
  const format = env.RELEASE_TAG_FORMAT || DEFAULT_TAG_FORMAT;
  const at = format.indexOf(VERSION);
  if (at === -1 || at !== format.length - VERSION.length || at !== format.lastIndexOf(VERSION)) {
    throw new Error(
      `RELEASE_TAG_FORMAT must be a prefix followed by \${version}, like "v\${version}" or "solid-v\${version}"; got "${format}".`,
    );
  }
  if (/[*?[\]\s]/.test(format.slice(0, at))) {
    throw new Error(`RELEASE_TAG_FORMAT's prefix can't contain spaces or glob characters; got "${format}".`);
  }
  return format;
}

/** What comes before the version in a tag: `v`, or `solid-v`. */
export function tagPrefix(format = tagFormat()) {
  return format.slice(0, -VERSION.length);
}

/** The tag for a version. */
export function formatTag(version, format = tagFormat()) {
  return `${tagPrefix(format)}${version}`;
}

/** The version a tag names, or null when the tag isn't in this format. */
export function versionOf(tag, format = tagFormat()) {
  const prefix = tagPrefix(format);
  if (!tag?.startsWith(prefix)) return null;
  const version = tag.slice(prefix.length);
  return /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/.test(version) ? version : null;
}

/**
 * `git describe` arguments that find the last stable tag in this format: its
 * prefix followed by a digit, and no prerelease part.
 */
export function stableTagPatterns(format = tagFormat()) {
  const prefix = tagPrefix(format);
  return [`--match=${prefix}[0-9]*`, `--exclude=${prefix}*-*`];
}
