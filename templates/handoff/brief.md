# <ID>: <one-line title>

Version 1. <Which step of the plan this is.> Risk: <normal | risky>. Every brief is reviewed against the code before building (roles rule 6); risky work (login, access, deleting data, money, secrets, production) also gets a fresh final review.

**Goal.** <What is true afterwards that is not true now, in two or three sentences. It is on the one page the owner answers with go, smaller or stop (roles rules 5 and 6); an unclear goal is asked first.>

**Owner's go.** <Date and the owner's words: go or smaller. "Small fix" if none is needed (roles rule 6).>
**Owner's goal quote.** <Their words.>
**Size.** <Tasks, new lines, what keeps running. Updated after every review round (roles rule 5).>
**Simplest version.** <The same three for the least that meets the goal; why not that, if this is more.>
**Owner decisions touched.** <Which, or "none". Changing one goes to the owner.>
**Reuse.** <The file to reuse, or why not. One line per part.>
**Edge cases.** <The ones that matter; each gets a test.>
**Load.** <The real load, named.>

**Where.** <Worktree path, branch, base commit. Everything outside it stays unchanged. Say what is off limits: push, PR, workflows, live systems, secrets.>

**Facts** (<who> checked, <date>).
- <A fact, and how it was checked. Mark each assumption as an assumption.>

## Build
1. <A change small enough to commit alone. End with how the builder knows it is done.>

## Proof
- <Each check shown failing on the old version and passing on the new: the command, and what it must print.>
- <What only a real run after merge can prove, listed so nobody assumes it.>

Report in <path>. Commit author <name and address>, small commits.

<!-- A changed brief is appended below as "# Version N (why)"; it says which earlier sections it replaces. Earlier versions are never edited (roles rule 2). Anything for the owner goes under "For the owner". -->
