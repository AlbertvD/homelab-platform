# Handoff: how the roles pass work

The rules are in [roles.md](roles.md) and apply in full. This page is only the mechanics: who talks how, where files go, how a turn ends.

## Who and where
- Three agents in Herdr panes, named `director`, `builder`, `reviewer`. The owner talks to the director.
- The staff engineer is not a pane: the director runs it as a helper (subagent) from `.claude/agents/staff-engineer.md`.
- The extra roles a repo's "Roles and steps" section names (`data-architect.md`, `designer.md`) are run the same way, unless that repo has its own.
- These role files are found only by sessions in homelab-platform; the installer does not copy them.
- One folder per project for the work, called HANDOFF below, outside the code and out of any public repo if it holds private details:
  `briefs/` (director writes), `reports/` (builder), `reviews/` (reviewer), `logs/` (director; one `tasks.md` row per task).
- Skeletons for each file are in `templates/handoff/`. Code changes happen in one worktree per task: `scripts/worktree.sh new <repo-dir> <task>`.

## Sending a message
`herdr agent prompt <name or pane> "<message>"`. Start with who you are. Do not block on the answer (`--wait`); the reply arrives as a new turn.

## Every task, in order
A small fix outside the risky list (rule 1) goes to one agent and skips steps 1 to 5; steps 6 and 7 still apply (the owner approves the merge).

1. Director checks the facts (rule 4; an unclear goal is asked first), then writes the one page, with what rule 5 lists. For one-task work the page is `briefs/<ID>.md` from `brief.md`; for larger work it is the design.
2. Staff engineer reads the page first, told the round; for one-task work it reviews the brief against the code in that read. Then the page with its verdict goes to the owner, who says go, smaller or stop (rule 6).
3. For larger work, director then writes a brief per task; the reviewer checks each against the code before building.
4. Builder reads the protocol, the rules and the brief, builds in the worktree, writes `reports/<ID>.md` from `report.md`.
5. Reviewer, fresh after `/clear`, gets the brief, the diff and the round number only, and writes `reviews/<ID>.md` from `review.md`.
6. Director answers every flag and finding (rule 8), pushes, opens the PR and merges after the owner's approval. Builder and reviewer do none of these.
7. Director adds the row to `logs/tasks.md` (`task-log.md`) and removes the worktree with `scripts/worktree.sh remove`. The task's line in the log ends with `proven with <item>` or `live, not proven`, and is updated when the item is seen.

## How a turn ends
One line: `DONE`, `BLOCKED` or `QUESTION`, then the path of the report or review. A reviewer ends with `approve`, `fix first` or `to the owner` and the path; the director takes `to the owner` to the owner before anything else happens.

## Clearing
- New task: send `/clear` to builder and reviewer, once they are idle and their file is saved, then the brief.
- Same task (new brief version, a fix, a second check): do not clear.
- A fresh final review always starts after `/clear`, with the brief, the diff and the round number only.
- What the next task needs goes in the brief or the log, never only in an agent's memory.

## Commits
Small, message says what and why, ending with `Co-Authored-By: <model name> <noreply@anthropic.com>`. The reviewer does not commit.
