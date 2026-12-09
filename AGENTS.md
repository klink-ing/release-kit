# Agent notes

## Changing the kit

`main` and the `v*` tags are protected. Changes go in by PR, squash-merged, once CI (`test`) and `check-pr` pass; no approval is needed. The PR title is a Conventional Commit and becomes the commit: `feat` and `fix` release a new `vX.Y.Z`, which repos then pin, so a dependency bump is a `fix`. Tags are never moved or deleted, because repos pin the kit by commit and Dependabot reads the tags.

## Agent skills

### Issue tracker

Issues are tracked in this repo's GitHub Issues (klink-ing/release-kit), through the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default triage labels, each named after its role: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
