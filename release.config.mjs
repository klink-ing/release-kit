/**
 * The kit's own releases: GitHub releases and vX.Y.Z tags only, no npm
 * package. Repos pin the kit's actions by commit and Dependabot reads these
 * tags to bump the pins. Notes come from the kit's own notes plugin.
 */
export default {
  branches: ["main"],
  tagFormat: "v${version}",
  plugins: [
    ["@semantic-release/commit-analyzer", { preset: "conventionalcommits" }],
    "./release/notes.mjs",
    "@semantic-release/github",
  ],
};
