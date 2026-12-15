# <ID>: <one-line title>

Version 1. <Which step of the plan this is.> Risk: <normal | risky>. Normal work gets one final review; risky work (login, access, deleting data, money, secrets, production) gets a design check first (roles rule 14).

**Goal.** <What is true afterwards that is not true now, in two or three sentences. Put it to the owner before writing the rest (roles rule 12).>

**Where.** <Worktree path, branch, base commit. Everything outside it stays unchanged. Say what is off limits: push, PR, workflows, live systems, secrets.>

**Facts** (<who> checked, <date>).
- <A fact, and how it was checked. Mark each assumption as an assumption.>

## Build
1. <A change small enough to commit alone. End with how the builder knows it is done.>

## Proof
- <Each check shown failing on the old version and passing on the new: the command, and what it must print.>
- <What only a real run after merge can prove, listed so nobody assumes it.>

Report in <path>. Commit author <name and address>, small commits.

<!-- A changed brief is appended below as "# Version N (why)", with additions only, never edited in place (roles rule 2). -->
