# <ID>: <one-line title>

Version 1. <Which step of the plan this is.> Risk: <normal | risky, as roles rule 1 lists it>. Every brief is reviewed against the code before building (roles rule 6).

**Goal.** <The owner's words, quoted. Then what is true afterwards that is not true now, in two or three sentences. It is on the one page the owner answers with go, smaller or stop (roles rules 5 and 6); an unclear goal is asked first.>

**Owner's go.** <Date, the owner's words, and the approved size: tasks, new lines, what keeps running. Never changed afterwards, except by a new go from the owner.>
**Task share.** <Only for one task of a larger design, where the size above is the whole design's: this task's approved share, and the total so far of the tasks already built (counted, not planned).>
**Size.** <Tasks, new lines, what keeps running. The current one: updated after every review round and new brief version; above the approved size it goes back to the owner (roles rule 5).>
**Simplest version.** <The same three for the least that meets the goal; why not that, if this is more.>
**Owner decisions touched.** <Which, or "none". Changing one goes to the owner.>
**Agreed pages and lessons.** <The repo's ADRs, architecture, standards and design pages this falls under, and any it wants to change (no page on the subject: say so). The OpenBrain lessons that apply: ids, or the searches that found none.>
**Reuse.** <What the other repos do, and the file to reuse, or why not. One line per part.>
**Edge cases.** <The ones that matter; each gets a test.>
**Load.** <The real load, named.>

**Where.** <Worktree path, branch, base commit. Everything outside it stays unchanged. Say what is off limits: push, PR, workflows, live systems, secrets.>

**Facts** (<who> checked, <date>).
- <A fact, and how it was checked. Mark each assumption as an assumption.>

## Build
1. <A change small enough to commit alone. End with how the builder knows it is done.>

## Proof
- <Each check shown failing on the old version and passing on the new: the command, and what it must print.>
- <The one real item that will be followed from start to end after go-live, and what shows the NEW version handled it; or "nothing goes live". What only that can prove is listed here, so nobody assumes it.>

Report in <path>. Commit author <name and address>, small commits.

<!-- A changed brief is appended below as "# Version N (why)"; it says which earlier sections it replaces. Earlier versions are never edited (roles rule 2). Anything for the owner goes under "For the owner". -->
