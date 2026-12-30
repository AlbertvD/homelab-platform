# Handoff: how the roles pass work

The rules are in [roles.md](roles.md) and apply in full. This page is only the mechanics: who talks how, where files go, how a turn ends.

## Who and where
- Three agents in Herdr panes, named `director`, `builder`, `reviewer`. The owner talks to the director.
- The staff engineer is not a pane: the director runs it as a helper (subagent) from `.claude/agents/staff-engineer.md`.
- A repo's "Roles and steps" section may name an extra role (`data-architect`, `designer`): run it the same way. A repo's own file of that name wins.
- Outside this repo, role files and skills load through links, not copies, into the main checkout on each machine (`ln -s`): `~/.claude/agents/<name>.md` to `.claude/agents/<name>.md` here for `staff-engineer`, `data-architect` and `designer`, and `~/.claude/skills/live-db-change` to `skills/live-db-change`. The installer makes no links.
- A link shows what that checkout holds. The director pulls on dev and the Mac right after each merge (`git -C ~/home/homelab-platform pull --ff-only`). Before running a helper, `git -C ~/home/homelab-platform fetch -q && git -C ~/home/homelab-platform diff --stat HEAD origin/main -- .claude/agents skills hooks` must print nothing. Start a new session to be sure of the new text.
- `hooks/lessons-check.ts` shows matching OpenBrain lessons with each prompt, in every repo under `~/home/`. It is not a link: one `UserPromptSubmit` entry in each machine's `~/.claude/settings.json` runs `cd <platform main checkout> && unset BUN_CONFIG_VERBOSE_FETCH && ~/.bun/bin/bun hooks/lessons-check.ts`, with `"timeout": 10`. Keep the `cd` and both `&&`: without the `cd` the session folder's `bunfig.toml` and `.env` are loaded, and with a `;` a missing checkout would run that folder's file of the same name. The `unset` keeps Bun from printing the request, key included. Switch-over: merge, pull on both machines, add the entry, see it answer in one app repo, and only then remove an older per-repo copy. Way back: remove the entry (or set `OPENBRAIN_LESSONS_HOOK=0`).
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

## On the dev box
- A fresh worktree has no commit hook, in a repo whose hooks come from `bun install`, until you run it there.
- `/tmp` is 2 GB of memory. Big files and `TMPDIR` for heavy work go under `~/scratch/<task>/`.
- Run independent parts at the same time; a heavy one (test suite, local database, image build, browser) waits behind the lock.
- A clean-up `rm` is its own command, where it can be read, not a line hidden in a script.

## Commits
Small, message says what and why, ending with `Co-Authored-By: <model name> <noreply@anthropic.com>`. The reviewer does not commit.
