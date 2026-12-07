// The kit's config with only the plugins that work offline, for
// ladder.test.sh. Versions and notes always; nothing reaches GitHub.
//
// With RELEASE_LADDER_PACK set, the kit's publish entries stay in, set to pack
// each package instead of publishing it.
import { releaseConfig } from "../release/config.mjs";

const PNPM = "@anolilab/semantic-release-pnpm";
const config = releaseConfig();
const pack = Boolean(process.env.RELEASE_LADDER_PACK);

export default {
  ...config,
  plugins: config.plugins.flatMap((plugin) => {
    const name = Array.isArray(plugin) ? plugin[0] : plugin;
    if (name === "@semantic-release/github") return [];
    if (name !== PNPM) return [plugin];
    return pack ? [[PNPM, { ...plugin[1], npmPublish: false, tarballDir: "." }]] : [];
  }),
};
