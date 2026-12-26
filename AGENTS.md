# AGENTS.md

This repo is the shared platform: reusable workflows, evals and the rules for working with them. Other repos pin a release of it, so a change here reaches all of them.

## Test it
- `make test-platform` runs every self-test: evals against fixtures, workflow version pins, the semgrep scan, the worktree script. Run it before every commit.
- Each eval or script gets a test in `tests/platform/` that fails first on bad input (an eval that cannot fail is a bug); make the test red, then green.
- Evals fail loudly through `eval_fail` in `evals/lib/common.sh`.

## Where things are
- Roles: director, staff engineer (`.claude/agents/staff-engineer.md`, run as a helper), builder, reviewer. Rules: `docs/guidance/roles.md`; mechanics: `docs/guidance/handoff.md`; skeletons: `templates/handoff/`; review checklist: `REVIEW.md`.
- Reuse and size rules, always loaded: `templates/rules/lean.md` (`.claude/rules/lean.md` is a link to it).
- App-repo version of this file: `templates/AGENTS.md`.

## Roles and steps
- Work: shared checks, workflows and rules. No extra role; the reviewer proves that each new or changed check can go red (`REVIEW.md` §4).
- Never skipped:
  - `make test-platform` before every commit ([Test it](#test-it)).
  - A new check or workflow is tried on one consuming repo first (`docs/gate.md`, "Connect an app repo").
  - Nothing private ([Keep it public-safe](#keep-it-public-safe)).
- Live: a merge changes nothing elsewhere. Each repo gets it when it raises its pin, by its own PR and release.
- Working under a director? The shared rules (`docs/guidance/roles.md` here) win over this file; a session on its own follows this file, and risky work still needs the owner's go.

## Keep it public-safe
This repo is public. Names of private apps, internal addresses, people and open security problems stay out of code, comments and commit messages.

## Work
One worktree per task: `scripts/worktree.sh new <repo-dir> <task>`. Consuming repos pin a commit, so a change reaches them when they raise the pin.
