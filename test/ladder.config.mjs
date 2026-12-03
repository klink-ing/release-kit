// The kit's config with only the plugins that work offline: versions and
// notes, without publishing to npm or GitHub. Used by ladder.test.sh.
import { fileURLToPath } from "node:url";
import config from "../release/config.mjs";

export default {
  ...config,
  plugins: [
    ["@semantic-release/commit-analyzer", { preset: "conventionalcommits" }],
    fileURLToPath(new URL("../release/notes.mjs", import.meta.url)),
  ],
};
