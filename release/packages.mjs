/**
 * The packages a release publishes, in lockstep: one version, one tag. A repo
 * names one directory with RELEASE_PKG_ROOT, or several with RELEASE_PKG_ROOTS,
 * one per line, relative to the repo root. They publish in the order listed,
 * so list a package before the packages that depend on it.
 */

/**
 * The package roots, from RELEASE_PKG_ROOTS or RELEASE_PKG_ROOT. Throws when
 * both name packages: `.` is the action's default for pkg-root, so it counts
 * as unset.
 */
export function packageRoots(env = process.env) {
  const roots = (env.RELEASE_PKG_ROOTS || "")
    .split("\n")
    .map((root) => root.trim())
    .filter(Boolean);
  const root = env.RELEASE_PKG_ROOT || ".";
  if (roots.length && root !== ".") {
    throw new Error(
      `Set the release action's pkg-root or pkg-roots, not both; got pkg-root "${root}" and pkg-roots "${roots.join(", ")}".`,
    );
  }
  return roots.length ? roots : [root];
}
