# AGENTS.md

Work here follows the shared platform rules. Read them before changing anything.

## Where things are
- Rules for the three roles: `docs/guidance/roles.md` in the platform repo, at the commit this repo pins in its CI workflow (`uses: …/homelab-platform/…@<commit>`). Handoff mechanics: `docs/guidance/handoff.md`. Skeletons: `templates/handoff/`.
- Review checklist: `REVIEW.md` in the platform repo, at the same pinned commit. Reviewers work through it in order.
- Platform rules for agents that do not read `.claude/rules/`: read `.claude/rules/platform/stack.md` always, and the others in that folder when you touch the files their `paths:` names. Do not edit them: when `checks.rules` is enforce, the gate (C8) compares them with the platform's copy. A rule file of this repo's own, outside `platform/`, that names a platform rule replaces it for this repo.
- This repo's own facts for the checks (folders, commands, each check's mode) live in `platform.config.json`, defined in the platform's `docs/gate.md`. Read them there; they are not repeated here.

## Run the checks locally
- Run `checks/run.sh <repo-dir>` from the pinned platform commit after committing, before every push: it runs the same checks as the gate. `checks/run.sh <repo-dir> --list` shows which checks and settings apply, and runs nothing. A check that cannot run here is a blocker to report, not to skip.

## The gate
Nothing merges or deploys unless the platform workflows pass on the exact commit being built.

## Roles
- **Director:** checks the facts, sets the goal with the owner, writes the brief, decides on every flag, and is the only one who pushes or merges, after the owner approves.
- **Builder:** writes the failing test first, builds only what the brief says, reports in `reports/`.
- **Reviewer:** checks the whole change against the brief and `REVIEW.md`, with proof, and writes `approve` or `fix first`.

A small fix needs one agent. Every brief is reviewed before building. Risky work (access, secrets, deleting data, money, production) also gets a fresh final reviewer.

## Worktrees
One per task, outside the repo: `scripts/worktree.sh new <repo-dir> <task>`, run from the platform repo at the pinned commit. Never edit, stash, reset or switch branches in the main checkout.
