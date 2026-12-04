/**
 * Fails a PR whose title isn't Conventional Commits, or whose release note is
 * missing or too long. Run by the check-pr action. See checkTitle and
 * checkReleaseNote in release-note.mjs for the rules. Reads PR_TITLE, PR_BODY,
 * HEAD_REF, BASE_REF, RELEASE_INTEGRATION_BRANCH and RELEASE_VERSION_POLICY.
 */
import { versionPolicy } from "./branches.mjs";
import { checkReleaseNote, checkTitle } from "./release-note.mjs";

const pr = {
  title: process.env.PR_TITLE ?? "",
  body: process.env.PR_BODY ?? "",
  headRef: process.env.HEAD_REF ?? "",
  baseRef: process.env.BASE_REF ?? "",
};

const problems = [
  ["PR title", checkTitle(pr.title, { headRef: pr.headRef, policy: versionPolicy() })],
  ["Release note", checkReleaseNote(pr)],
].filter(([, problem]) => problem);

for (const [title, problem] of problems) {
  console.log(`::error title=${title}::${problem}`);
}
if (problems.length) process.exit(1);
console.log("The title and release note are fine.");
