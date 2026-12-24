# Report <ID> (builder, <model>), brief version <N>

Worktree <path>, branch <name>, from <base commit>.

## Commits and files
- <short hash> <what and why>; files: <list>

## Reused / new because
- <Each part: the file reused, or why it is new. Copied code: why it was not moved to one place.>
- Lessons: <ids and what each changed, or "none found" with the searches; or "no OpenBrain tool".>

## Proof
First failing, then passing, for each brief point:

| Check | Before (red) | After (green) |
|---|---|---|
| <what is checked> | `<command>`: <output that failed> | `<same command>`: <output that passed> |

For each safeguard or edge case the brief or its review names: break it, name the test that went red, or write 'no test'.

Name any check that was not shown red first, and why.

## Not proven
- <What needs a real run, a live system or a person.>

## Left behind
- <What still runs or was kept: what, where, why, and who removes it when; or "nothing".>

## What the brief had wrong
- <Facts that did not hold, missing sections, unclear wording.>

## What I would have done differently
- <Design or process, one line each.>

## Flags (roles rule 11)
- <Something wrong or better elsewhere, sent to the director; not fixed here.>

<DONE | BLOCKED | QUESTION>: <this file's path>
