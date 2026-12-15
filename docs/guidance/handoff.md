# Handoff: how the three roles pass work

The rules are in [roles.md](roles.md) and apply in full. This page is only the mechanics: who talks how, where files go, how a turn ends.

## Who and where
- Three agents in Herdr panes, named `director`, `builder`, `reviewer`. The owner talks to the director.
- One folder per project for the work, called HANDOFF below, outside the code and out of any public repo if it holds private details:
  `briefs/` (director writes), `reports/` (builder), `reviews/` (reviewer), `logs/` (director; one `tasks.md` row per task).
- Skeletons for each file are in `templates/handoff/`. Code changes happen in one worktree per task: `scripts/worktree.sh new <repo-dir> <task>`.

## Sending a message
`herdr agent prompt <name or pane> "<message>"`. Start with who you are. Do not block on the answer (`--wait`); the reply arrives as a new turn.

## Every task, in order
1. Director checks the facts and puts goal and assumptions to the owner (rule 4), then writes `briefs/<ID>.md` from `brief.md`.
2. Reviewer checks every brief before building; for risky work it also answers the "simpler safe way?" question (rule 6).
3. Builder reads the protocol, the rules and the brief, builds in the worktree, writes `reports/<ID>.md` from `report.md`.
4. Reviewer, fresh after `/clear`, gets the brief and the diff only, and writes `reviews/<ID>.md` from `review.md`.
5. Director answers every flag and finding (rule 8), pushes, opens the PR and merges after the owner's approval. Builder and reviewer do none of these.
6. Director adds the row to `logs/tasks.md` (`task-log.md`) and removes the worktree with `scripts/worktree.sh remove`.

## How a turn ends
One line: `DONE`, `BLOCKED` or `QUESTION`, then the path of the report or review. A reviewer ends with `approve` or `fix first` and the path.

## Clearing
- New task: send `/clear` to builder and reviewer, once they are idle and their file is saved, then the brief.
- Same task (new brief version, a fix, a second check): do not clear.
- A fresh final review always starts after `/clear`, with the brief and the diff only.
- What the next task needs goes in the brief or the log, never only in an agent's memory.

## Commits
Small, message says what and why, ending with `Co-Authored-By: <model name> <noreply@anthropic.com>`. The reviewer does not commit.
