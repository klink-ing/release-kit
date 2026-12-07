import assert from "node:assert/strict";
import { describe, it } from "node:test";
import {
  isBotMerged,
  isHotfixTarget,
  isPromotion,
  isStablePromotion,
  isSync,
  ladder,
  versionPolicy,
} from "./branches.mjs";
import {
  checkReleaseNote,
  checkTitle,
  extractReleaseNote,
  extractReleaseNotes,
  normalizeNote,
  parseCommit,
} from "./release-note.mjs";
import { generateSections, pickPromotion, renderNotes, repoSlug } from "./notes.mjs";
import { releaseConfig } from "./config.mjs";
import { nextVersion, previewComment } from "./preview.mjs";
import { formatTag, stableTagPatterns, tagFormat, tagPrefix, versionOf } from "./tags.mjs";

const body = (note) =>
  `## Summary\n\nLots of detail.\n\n## Release note\n\n${note}\n\n## Test plan\n\n- [x] ran it`;

const WRITTEN = [
  "Pills now animate between sizes.",
  "",
  "### Fixes",
  "",
  "- Borders no longer clip on small pills.",
].join("\n");
const promotionBody = (notes) =>
  `## Summary\n\nPromotes alpha.\n\n## Release notes\n\n<!-- guidance -->\n${notes}\n\n---\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)`;

describe("extractReleaseNote", () => {
  it("takes the paragraph under the heading, up to the next one", () => {
    assert.equal(extractReleaseNote(body("Adds `x`.")), "Adds `x`.");
  });
  it("accepts ### and 'notes', in any case, at the end of the body", () => {
    assert.equal(extractReleaseNote("Intro\n\n### release Notes\nFixes y.\n"), "Fixes y.");
  });
  it("drops the template's comments", () => {
    assert.equal(
      extractReleaseNote("## Release note\n\n<!--\n  guidance\n-->\nFixes y."),
      "Fixes y.",
    );
  });
  it("is null without the heading and empty when there's nothing under it", () => {
    assert.equal(extractReleaseNote("## Summary\n\nNo note here."), null);
    assert.equal(extractReleaseNote(null), null);
    assert.equal(extractReleaseNote("## Release note\n\n<!-- guidance -->\n\n## Test plan"), "");
  });
  it("takes only the first paragraph, so a footer after it stays out", () => {
    assert.equal(
      extractReleaseNote("## Release note\n\nAdds `x`.\n\n🤖 Generated with [Claude Code](x)"),
      "Adds `x`.",
    );
    assert.equal(
      extractReleaseNote("## Release note\n<!-- guidance -->\n\nAdds `x`\nacross lines.\n\nMore."),
      "Adds `x`\nacross lines.",
    );
  });
  it("handles CRLF bodies", () => {
    assert.equal(extractReleaseNote("## Release note\r\n\r\nFixes y.\r\n## Next"), "Fixes y.");
  });
});

describe("extractReleaseNotes", () => {
  it("keeps the whole section, ### headings and lists too, up to --- or the next ##", () => {
    assert.equal(extractReleaseNotes(promotionBody(WRITTEN)), WRITTEN);
    assert.equal(
      extractReleaseNotes(`## Release notes\n\n${WRITTEN}\n\n## Test plan\n\nx`),
      WRITTEN,
    );
  });
  it("is null without the heading and empty when there's only guidance", () => {
    assert.equal(extractReleaseNotes("## Summary\n\nx"), null);
    assert.equal(extractReleaseNotes(promotionBody("")), "");
  });
  it("finds them below the template's own '## Release note' heading", () => {
    const templated = `## Release note\n\n<!-- guidance -->\n\n## Release notes\n\n${WRITTEN}`;
    assert.equal(extractReleaseNotes(templated), WRITTEN);
  });
  it("isn't ended by a --- or heading inside a comment", () => {
    const body = `## Release notes\n\n<!--\n---\n## not the end\n-->\n${WRITTEN}\n\n---\n\nfooter`;
    assert.equal(extractReleaseNotes(body), WRITTEN);
  });
  it("doesn't end inside a code block", () => {
    const notes = "Renamed.\n\n```sh\n# before\nnpm i a\n---\n```\n\nAfter the code.";
    assert.equal(extractReleaseNotes(`## Release notes\n\n${notes}\n\n---\n\nfooter`), notes);
  });
});

describe("normalizeNote", () => {
  it("makes one capitalised line ending in a full stop", () => {
    assert.equal(normalizeNote("adds `x`\n  to the  plugin"), "Adds `x` to the plugin.");
  });
  it("keeps existing end punctuation, code and parentheses", () => {
    assert.equal(normalizeNote("Use `x`"), "Use `x`");
    assert.equal(normalizeNote("Fixed (finally)"), "Fixed (finally)");
    assert.equal(normalizeNote("Done!"), "Done!");
  });
});

describe("parseCommit", () => {
  it("reads type, scope, subject and PR number", () => {
    assert.deepEqual(
      (({ type, scope, subject, breaking, pr }) => ({ type, scope, subject, breaking, pr }))(
        parseCommit("feat(pill): add ease (#38)\n\nbody"),
      ),
      { type: "feat", scope: "pill", subject: "add ease", breaking: false, pr: 38 },
    );
  });
  it("sees breaking changes in the header and in a footer", () => {
    assert.equal(parseCommit("feat!: rename").breaking, true);
    assert.equal(parseCommit("fix(x)!: rename").breaking, true);
    assert.equal(parseCommit("fix: y\n\nBREAKING CHANGE: z").breaking, true);
    assert.equal(parseCommit("fix: y\n\nBREAKING-CHANGE: z").breaking, true);
    assert.equal(parseCommit("fix: y\n\nnot a BREAKING CHANGE: z").breaking, false);
  });
  it("has no type for the bot's merges", () => {
    assert.equal(parseCommit("Merge stable into main").type, null);
    assert.equal(parseCommit("Merge stable into beta (#43)").type, null);
  });
});

describe("branches", () => {
  it("climbs integration → beta → stable, with the integration branch's name configurable", () => {
    assert.deepEqual(ladder(), ["main", "beta", "stable"]);
    assert.deepEqual(ladder("master"), ["master", "beta", "stable"]);
  });
  it("calls any step up a promotion, skipping beta or not", () => {
    for (const [headRef, baseRef] of [
      ["main", "beta"],
      ["main", "stable"],
      ["beta", "stable"],
    ]) {
      assert.ok(isPromotion({ headRef, baseRef }, "main"), `${headRef}→${baseRef}`);
    }
    assert.ok(isPromotion({ headRef: "master", baseRef: "stable" }, "master"));
    assert.ok(!isPromotion({ headRef: "stable", baseRef: "beta" }, "main"));
    assert.ok(!isPromotion({ headRef: "claude/x", baseRef: "stable" }, "main"));
    assert.ok(!isPromotion({ headRef: "main", baseRef: "stable" }, "master"));
  });
  it("only calls a promotion into stable a stable promotion", () => {
    assert.ok(isStablePromotion({ headRef: "beta", baseRef: "stable" }, "main"));
    assert.ok(isStablePromotion({ headRef: "main", baseRef: "stable" }, "main"));
    assert.ok(!isStablePromotion({ headRef: "main", baseRef: "beta" }, "main"));
  });
  it("calls a step down, or a sync/* branch below stable, a sync", () => {
    assert.ok(isSync({ headRef: "stable", baseRef: "main" }, "main"));
    assert.ok(isSync({ headRef: "stable", baseRef: "beta" }, "main"));
    assert.ok(isSync({ headRef: "beta", baseRef: "main" }, "main"));
    assert.ok(isSync({ headRef: "sync/stable-into-main", baseRef: "main" }, "main"));
    assert.ok(!isSync({ headRef: "sync/x", baseRef: "stable" }, "main"));
    assert.ok(!isSync({ headRef: "main", baseRef: "stable" }, "main"));
  });
  it("leaves release and sync/* branches to the bot, and treats PRs into beta and stable as hotfixes", () => {
    for (const head of ["main", "beta", "stable", "sync/x"]) assert.ok(isBotMerged(head, "main"));
    assert.ok(!isBotMerged("fix/x", "main"));
    assert.ok(isHotfixTarget("stable") && isHotfixTarget("beta") && !isHotfixTarget("main"));
  });
});

describe("checkTitle", () => {
  it("takes Conventional Commits with the allowed types", () => {
    for (const title of ["feat: x", "fix(pill): x", "perf!: x", "feat(a b)!: x", "revert: x"]) {
      assert.equal(checkTitle(title), null, title);
    }
  });
  it("rejects other types, a ! before the scope, and a missing space", () => {
    for (const title of ["refactor: x", "build: x", "feat!(a): x", "feat:x", "Feat: x", "x"]) {
      assert.match(checkTitle(title), /must be `type\(scope\): description`/, title);
    }
  });
});

describe("checkTitle under follow-upstream", () => {
  const check = (title, headRef = "claude/x") => checkTitle(title, { headRef, policy: "follow-upstream" });
  it("takes patch-level and non-releasing types from any branch", () => {
    for (const title of ["fix: x", "perf(menu): x", "chore: x", "docs: x"]) {
      assert.equal(check(title), null, title);
    }
  });
  it("refuses feat and breaking changes outside sync/* PRs", () => {
    assert.match(check("feat: x"), /minor versions follow the upstream project/);
    assert.match(check("feat(menu): x"), /minor versions follow the upstream project/);
    assert.match(check("fix!: x"), /major versions follow the upstream project/);
    assert.match(check("feat!: x", "stable"), /major versions follow the upstream project/);
  });
  it("takes feat and breaking changes on sync/* PRs", () => {
    assert.equal(check("feat: sync upstream 1.10.0", "sync/upstream-1.10.0"), null);
    assert.equal(check("feat!: sync upstream 2.0.0", "sync/upstream-2.0.0"), null);
  });
  it("still checks the format first", () => {
    assert.match(check("refactor: x"), /must be `type\(scope\): description`/);
  });
  it("leaves semver repos alone", () => {
    assert.equal(checkTitle("feat: x", { headRef: "claude/x", policy: "semver" }), null);
  });
});

describe("versionPolicy", () => {
  it("defaults to semver and refuses unknown policies", () => {
    assert.equal(versionPolicy({}), "semver");
    assert.equal(versionPolicy({ RELEASE_VERSION_POLICY: "follow-upstream" }), "follow-upstream");
    assert.throws(() => versionPolicy({ RELEASE_VERSION_POLICY: "calver" }), /must be one of/);
  });
});

describe("tags", () => {
  const solid = "solid-v${version}";
  it("defaults to v${version}", () => {
    assert.equal(tagFormat({}), "v${version}");
    assert.equal(tagPrefix("v${version}"), "v");
  });
  it("takes a prefix and refuses anything else", () => {
    assert.equal(tagFormat({ RELEASE_TAG_FORMAT: solid }), solid);
    for (const format of ["${version}-solid", "v${version}${version}", "release", "v*${version}"]) {
      assert.throws(() => tagFormat({ RELEASE_TAG_FORMAT: format }), /RELEASE_TAG_FORMAT/, format);
    }
  });
  it("formats and reads tags in the format only", () => {
    assert.equal(formatTag("1.9.1", solid), "solid-v1.9.1");
    assert.equal(versionOf("solid-v1.9.1", solid), "1.9.1");
    assert.equal(versionOf("solid-v1.10.0-alpha.2", solid), "1.10.0-alpha.2");
    assert.equal(versionOf("v1.7.0", solid), null);
    assert.equal(versionOf("solid-vnext", solid), null);
  });
  it("matches stable tags with the prefix, even one containing a dash", () => {
    assert.deepEqual(stableTagPatterns(solid), ["--match=solid-v[0-9]*", "--exclude=solid-v*-*"]);
  });
});

describe("releaseConfig", () => {
  const PNPM = "@anolilab/semantic-release-pnpm";
  const published = (env) =>
    releaseConfig(env)
      .plugins.filter((plugin) => Array.isArray(plugin) && plugin[0] === PNPM)
      .map(([, options]) => options);
  it("publishes every root in RELEASE_PKG_ROOTS, in order", () => {
    assert.deepEqual(published({ RELEASE_PKG_ROOTS: "packages/utils\npackages/markers" }), [
      { pkgRoot: "packages/utils", npmPublish: true },
      { pkgRoot: "packages/markers", npmPublish: true },
    ]);
  });
  it("keeps the other plugins, with their options, around the publish entries", () => {
    const [analyzer, notes, utils, markers, github] = releaseConfig({ RELEASE_PKG_ROOTS: "a\nb" }).plugins;
    assert.deepEqual(analyzer, ["@semantic-release/commit-analyzer", { preset: "conventionalcommits" }]);
    assert.match(notes, /\/release\/notes\.mjs$/);
    assert.deepEqual([utils[0], markers[0]], [PNPM, PNPM]);
    assert.deepEqual(github, ["@semantic-release/github", { failCommentCondition: false }]);
  });
  it("ignores blank lines and spaces around each root", () => {
    assert.deepEqual(
      published({ RELEASE_PKG_ROOTS: "\n  packages/utils \n\npackages/markers\n" }).map((o) => o.pkgRoot),
      ["packages/utils", "packages/markers"],
    );
  });
  it("refuses a pkg-root alongside pkg-roots", () => {
    assert.throws(
      () => releaseConfig({ RELEASE_PKG_ROOT: "packages/shorthand", RELEASE_PKG_ROOTS: "packages/markers" }),
      /pkg-root.*pkg-roots/,
    );
  });
  it("takes pkg-roots alongside the default pkg-root", () => {
    assert.deepEqual(
      published({ RELEASE_PKG_ROOT: ".", RELEASE_PKG_ROOTS: "packages/markers" }).map((o) => o.pkgRoot),
      ["packages/markers"],
    );
  });
  it("publishes pkg-root alone, or the repo root by default", () => {
    assert.deepEqual(published({ RELEASE_PKG_ROOT: "package" }), [{ pkgRoot: "package", npmPublish: true }]);
    assert.deepEqual(published({}), [{ pkgRoot: ".", npmPublish: true }]);
  });
});

describe("checkReleaseNote", () => {
  const check = (title, text, { headRef = "claude/x", baseRef = "main" } = {}) =>
    checkReleaseNote(
      {
        title,
        body: text === undefined ? "## Summary\n\nx" : body(text),
        headRef,
        baseRef,
      },
      "main",
    );

  it("needs nothing on promotions and syncs: the preview checks a promotion's notes", () => {
    for (const [headRef, baseRef] of [
      ["main", "stable"],
      ["beta", "stable"],
      ["main", "beta"],
      ["stable", "main"],
      ["beta", "main"],
      ["sync/stable-into-main", "main"],
    ]) {
      assert.equal(
        check("feat!: x", undefined, { headRef, baseRef }),
        null,
        `${headRef}→${baseRef}`,
      );
    }
  });
  it("leaves the note optional on PRs into the integration branch", () => {
    for (const title of ["feat: x", "fix(pill): x", "perf: x", "chore: x"]) {
      assert.equal(check(title, undefined), null, title);
      assert.equal(check(title, "<!-- guidance -->"), null, `${title}, empty`);
      assert.equal(check(title, "None"), null, `${title}, None`);
    }
  });
  it("requires one on feature, fix and performance hotfixes into stable or beta, though 'None' will do", () => {
    for (const baseRef of ["stable", "beta"]) {
      for (const title of ["feat: x", "fix(pill): x", "perf: x"]) {
        assert.match(check(title, undefined, { baseRef }), /hotfixes, released straight away/);
        assert.match(check(title, "<!-- guidance -->", { baseRef }), /straight away/);
        assert.equal(check(title, "None.", { baseRef }), null);
      }
      assert.equal(check("chore: x", undefined, { baseRef }), null);
    }
  });
  it("requires a real one on breaking changes, into any branch", () => {
    for (const baseRef of ["main", "stable"]) {
      assert.match(check("feat!: x", undefined, { baseRef }), /breaking change, so it needs/);
      assert.match(check("chore!: x", "None", { baseRef }), /can't be "None"/);
      assert.equal(check("fix!: x", "Rename `--a` to `--b`.", { baseRef }), null);
    }
  });
  it("wants one short paragraph, wherever there's a note", () => {
    assert.equal(check("feat: x", "One.\n\nA footer after it is fine."), null);
    assert.match(check("feat: x", "- a\n- b"), /not a list/);
    assert.match(check("chore: x", "1. a"), /not a list/);
    assert.match(check("feat: x", "a".repeat(300)), /is 301 characters; keep it under 300/);
    assert.equal(check("feat: x", "a".repeat(299)), null);
  });
});

const prs = {
  38: body("New `squircle-pill` utility."),
  40: "## Summary\n\nNo note in the PR.",
  44: body("None"),
  45: body("Rename `--a` to `--b`."),
  50: promotionBody(WRITTEN),
  51: promotionBody(""),
};
const fetchPrBody = async (n) => prs[n] ?? null;
const asCommits = (messages) =>
  messages.map((message, i) => ({ message, hash: `${i}`.repeat(40) }));

describe("generateSections", () => {
  const generate = (messages, extra = {}) =>
    generateSections({ commits: asCommits(messages), fetchPrBody, slug: "o/r", ...extra });

  it("gives each feature, fix and performance change a line: its note, else its title", async () => {
    assert.equal(
      await generate([
        "Merge main into alpha",
        "chore(demos): hide pages (#41)",
        "feat: export defaults (#40)",
        "fix: crease (#39)\n\n## Release note\n\nfixes the crease in Safari",
        "feat: Add pill (#38)",
        "feat(demos): demo only (#44)",
      ]),
      [
        "### Features",
        "",
        "- Export defaults. ([#40](https://github.com/o/r/pull/40))",
        "- New `squircle-pill` utility. ([#38](https://github.com/o/r/pull/38))",
        "",
        "### Fixes",
        "",
        "- Fixes the crease in Safari. ([#39](https://github.com/o/r/pull/39))",
      ].join("\n"),
    );
  });
  it("puts breaking changes first, whatever their type, and never drops them", async () => {
    const sections = await generate(["fix!: rename (#45)", "feat!: other (#44)", "feat: x (#38)"]);
    assert.match(
      sections,
      /^### Breaking changes\n\n- Rename `--a` to `--b`\. \(\[#45\]\(.*\)\)\n- Other\. \(\[#44\]/,
    );
  });
  it("links the commit when there's no PR, and is empty when nothing makes a line", async () => {
    assert.match(
      await generate(["fix: direct push"]),
      /- Direct push\. \(\[0000000\]\(https:\/\/github\.com\/o\/r\/commit\/0{40}\)\)/,
    );
    assert.equal(await generate(["chore: x", "feat(demos): demo only (#44)"]), "");
  });
  it("falls back to the commit's note when GitHub can't be read", async () => {
    const sections = await generate(["feat: x (#60)\n\n## Release note\n\nfrom the commit"], {
      fetchPrBody: async () => null,
    });
    assert.match(sections, /- From the commit\. \(\[#60\]/);
  });
});

describe("renderNotes", () => {
  const render = (messages, extra = {}) =>
    renderNotes({
      stable: true,
      version: "0.12.0",
      previousTag: "v0.11.0",
      tag: "v0.12.0",
      date: "2026-11-02",
      slug: "o/r",
      commits: asCommits(messages),
      fetchPrBody,
      ...extra,
    });
  const TITLE = "## [0.12.0](https://github.com/o/r/compare/v0.11.0...v0.12.0) (2026-11-02)";

  it("publishes a stable promotion's written notes as they are", async () => {
    const result = await render(["feat: Add pill (#38)"], { promotion: 50 });
    assert.deepEqual(result, {
      markdown: `${TITLE}\n\n${WRITTEN}\n`,
      written: true,
      promotion: 50,
    });
  });
  it("generates them for a hotfix, which no promotion made", async () => {
    const hotfix = await render(["fix: crease (#39)\n\n## Release note\n\nfixes it"]);
    assert.equal(hotfix.written, false);
    assert.equal(hotfix.promotion, null);
    assert.match(hotfix.markdown, /### Fixes\n\n- Fixes it\./);
    const unreadable = await render(["feat: Add pill (#38)"], { promotion: 99 });
    assert.equal(unreadable.written, false);
    assert.equal(unreadable.promotion, 99);
  });
  it("never publishes 'None' as a release's notes", async () => {
    prs[52] = promotionBody("None");
    const result = await render(["feat: Add pill (#38)"], { promotion: 52 });
    assert.equal(result.written, false);
    assert.match(result.markdown, /### Features\n\n- New `squircle-pill` utility\./);
  });
  it("generates them when the promotion has none, so a release is never blank", async () => {
    const result = await render(["Merge stable into main", "feat: Add pill (#38)"], {
      promotion: 51,
    });
    assert.equal(result.written, false);
    assert.equal(result.promotion, 51);
    assert.match(result.markdown, /### Features\n\n- New `squircle-pill` utility\./);
  });
  it("generates them for prereleases and for hotfixes straight into stable", async () => {
    const promotedToBeta = await render(["feat: Add pill (#38)"], {
      stable: false,
      promotion: 50,
    });
    assert.equal(promotedToBeta.written, false);
    assert.equal(promotedToBeta.promotion, null);
    const hotfix = await render(["fix: crease (#39)\n\n## Release note\n\nfixes it"]);
    assert.equal(
      hotfix.markdown,
      `${TITLE}\n\n### Fixes\n\n- Fixes it. ([#39](https://github.com/o/r/pull/39))\n`,
    );
  });
  it("says when nothing is user-facing, and has no compare link for a first release", async () => {
    const { markdown } = await render(["chore: x"], { previousTag: undefined, stable: false });
    assert.equal(markdown, "## 0.12.0 (2026-11-02)\n\nNo user-facing changes.\n");
  });
});

describe("pickPromotion", () => {
  const pull = (number, head, sha, base = "stable", labels = ["promote"]) => ({
    number,
    base: { ref: base },
    head: { ref: head, sha },
    labels: labels.map((name) => ({ name })),
  });
  it("finds the PR into stable from the integration branch or beta whose head is the released commit", async () => {
    const pulls = [
      pull(7, "fix/x", "aaa"),
      pull(8, "main", "bbb", "beta"),
      pull(9, "main", "ccc"),
      pull(10, "beta", "ddd"),
    ];
    assert.equal(await pickPromotion(pulls, "ccc", "main"), 9);
    assert.equal(await pickPromotion(pulls, "ddd", "main"), 10);
  });
  it("finds none for a hotfix, a promotion into beta, or another integration branch", async () => {
    const pulls = [pull(7, "fix/x", "aaa"), pull(8, "main", "bbb", "beta"), pull(9, "main", "ccc")];
    assert.equal(await pickPromotion(pulls, "aaa", "main"), null);
    assert.equal(await pickPromotion(pulls, "bbb", "main"), null);
    assert.equal(await pickPromotion(pulls, "ccc", "master"), null);
  });
  it("finds a labeled PR whose head moved on past the released commit", async () => {
    const asked = [];
    const contains = async (sha, head) => {
      asked.push(head);
      return sha === "ccc" && head === "eee";
    };
    const pulls = [pull(11, "main", "fff", "stable", []), pull(9, "main", "eee"), pull(8, "main", "ccc")];
    assert.equal(await pickPromotion(pulls, "ccc", "main", contains), 9);
    assert.deepEqual(asked, ["eee"], "an unlabeled PR isn't asked about");
    assert.equal(await pickPromotion(pulls, "zzz", "main", contains), null);
  });
});

describe("previewComment", () => {
  const preview = (prBody, messages, extra = {}) =>
    previewComment({
      baseRef: "stable",
      headRef: "main",
      integration: "main",
      commits: asCommits(messages),
      previousTag: "v0.11.0",
      prBody,
      fetchPrBody,
      slug: "o/r",
      date: "2026-11-02",
      ...extra,
    });

  it("shows the written notes as published, with the changes since the last stable release folded away", async () => {
    const { comment, ok } = await preview(promotionBody(WRITTEN), ["feat: Add pill (#38)"]);
    assert.equal(ok, true);
    assert.match(comment, /^<!-- release-notes-preview -->\n/);
    assert.match(comment, /releases \*\*0\.12\.0\*\* with this PR's "Release notes", as written/);
    assert.ok(comment.includes(`(2026-11-02)\n\n${WRITTEN}\n\n---`));
    assert.match(
      comment,
      /<details>\n<summary>Changes since v0\.11\.0[\s\S]*- New `squircle-pill` utility\.[\s\S]*<\/details>\n$/,
    );
  });
  it("titles them like the release does, with no compare link without a repository", async () => {
    const { comment } = await preview(promotionBody(WRITTEN), ["feat: Add pill (#38)"], {
      slug: null,
    });
    assert.ok(comment.includes(`## 0.12.0 (2026-11-02)\n\n${WRITTEN}`));
    assert.ok(!comment.includes("github.com/null"));
  });
  it("fails, asking for them with the changes to write them from, when they're missing", async () => {
    const { comment, ok } = await preview(promotionBody(""), ["feat: Add pill (#38)"]);
    assert.equal(ok, false);
    assert.match(
      comment,
      /\[!IMPORTANT\]\n> Write 0\.12\.0's notes under a `## Release notes` heading/,
    );
    assert.match(comment, /\*\*Changes since v0\.11\.0\*\*[\s\S]*- New `squircle-pill` utility\./);
    assert.ok(!comment.includes("<details>"));
  });
  it("doesn't take 'None' for the notes of a promotion that releases something", async () => {
    const { comment, ok } = await preview(promotionBody("None"), ["feat: Add pill (#38)"]);
    assert.equal(ok, false);
    assert.match(comment, /"None" won't do: this promotion releases 0\.12\.0/);
  });
  it("warns about a major release", async () => {
    const { comment } = await preview(promotionBody(WRITTEN), ["fix!: rename (#45)"]);
    assert.match(comment, /\*\*1\.0\.0 is a major release\*\*/);
    assert.match(comment, /### Breaking changes\n\n- Rename `--a` to `--b`\./);
  });
  it("asks for a first release's notes when stable has no tag yet", async () => {
    const { comment, ok } = await preview("", ["feat: Add pill (#38)"], { previousTag: null });
    assert.equal(ok, false);
    assert.match(comment, /Write 1\.0\.0's notes/);
    assert.match(comment, /\*\*Changes since the start\*\*/);
  });
  it("needs no notes when promoting releases nothing", async () => {
    const { comment, ok } = await preview("", ["chore: x"]);
    assert.equal(ok, true);
    assert.match(comment, /Promoting this releases nothing[\s\S]*It needs no release notes\./);
  });
  it("shows generated notes for a promotion into beta, which needs none written", async () => {
    const { comment, ok } = await preview("", ["feat: Add pill (#38)"], { baseRef: "beta" });
    assert.equal(ok, true);
    assert.match(comment, /releases the next beta, with notes generated from its PRs/);
    assert.match(
      comment,
      /## Next beta \(2026-11-02\)\n\n### Features\n\n- New `squircle-pill` utility\./,
    );
  });
});

describe("nextVersion", () => {
  const commits = (...messages) => messages.map((message) => ({ message }));
  it("bumps like commit-analyzer, including major on 0.x", () => {
    assert.equal(nextVersion("v0.10.0", commits("chore: x", "feat: y")), "0.11.0");
    assert.equal(nextVersion("v0.10.3", commits("fix: y", "Merge stable into main")), "0.10.4");
    assert.equal(nextVersion("v0.10.0", commits("feat: y", "fix!: z")), "1.0.0");
    assert.equal(nextVersion("v0.10.0", commits("chore: x", "Merge stable into main")), null);
  });
  it("reads tags in the repo's format", () => {
    const solid = "solid-v${version}";
    assert.equal(nextVersion("solid-v1.9.0", commits("fix: y"), solid), "1.9.1");
    assert.equal(nextVersion("solid-v1.9.3", commits("feat: sync"), solid), "1.10.0");
    assert.throws(() => nextVersion("v1.7.0", commits("fix: y"), solid), /isn't a release tag/);
  });
  it("makes the first release 1.0.0, as semantic-release does", () => {
    assert.equal(nextVersion(null, commits("fix: y")), "1.0.0");
    assert.equal(nextVersion(null, commits("chore: y")), null);
  });
});

describe("repoSlug", () => {
  it("prefers GITHUB_REPOSITORY, then reads the URL", () => {
    assert.equal(repoSlug("x", { GITHUB_REPOSITORY: "a/b" }), "a/b");
    assert.equal(repoSlug("https://github.com/klink-ing/squircle.git", {}), "klink-ing/squircle");
    assert.equal(repoSlug("git@github.com:klink-ing/squircle.git", {}), "klink-ing/squircle");
    assert.equal(repoSlug("file:///tmp/x", {}), null);
  });
});
