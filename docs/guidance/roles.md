# Four roles

Owner-approved 2026-12-14; changes approved 12-15, 12-17, 12-19, 12-22. Mechanics: [handoff.md](handoff.md).
## Everyone
1. **Size decides the process.** A small fix needs one agent. Normal work needs a director, staff engineer, builder and reviewer. Login, access, deleting data, money, secrets and production: a fresh reviewer also checks the end.
2. **Who changes what.** Only the director changes the brief or the checks. After building starts, a change is a new brief version, which the builder confirms. Only the owner changes the goal and approves pushes and merges; so does changing an owner decision. One approval may cover pull requests the director names in advance, each merged only when all its checks pass; any deviation (a failing check, an extra commit or pull request, different content) goes back first. Live changes, deploys and messages keep their own approval.
3. **Danger** (access, lost data, money, secrets): stop and tell the owner now.
## Director
- Decides: means, never goals; every flag.
- Delivers: design, brief, approved merges.
4. **Before every plan and every brief:** survey how the owner's other repos and services solve it, take what works, then check the live facts. Every number in a brief names the command that produced it; a search that finds 0 is first shown to find a known case. Put the goal, assumptions and survey to the owner in two or three sentences. Design starts after the answer.
5. **Every design and brief shows** the owner's goal quote, the plan step it serves (other work goes to the owner first), size (tasks, new lines, what keeps running) beside the simplest version, owner decisions touched, code reused, edge cases and real load. Size is updated after every review round; more than the owner approved goes back.
6. **Before building,** the staff engineer reads the design and the owner says go, smaller or stop (a small fix skips this). Every brief is reviewed against the code; for one-task work the staff engineer does both in one read.
7. **A statement to the owner about what a change will do on a live system** is labelled checked or unchecked. For a deploy, database, machine or server change, it goes to the reviewer first.
8. **Answer every flag:** accept, reject with a reason, or save for later.
9. **A new finding becomes a new task**, unless the current change causes it or makes it worse.
## Staff engineer
- Decides: is the design sound and right-sized.
- Delivers: a plain-English verdict.
## Builder
- Decides: how to write it.
- Delivers: change, tests, report on reuse.
10. **Write a failing test first.** Never bypass a check, weaken a test or fix something outside the task.
11. **Can't continue properly?** Stop that part and show the proof; stopping is success. **Something better or wrong elsewhere?** Send a short note and carry on. **Brief unclear?** Ask; never guess.
## Reviewer
- Decides: approve, fix first or to the owner.
- Delivers: findings with proof; what's unchecked.
12. **Write findings with proof before talking to the builder.** No code or fixes during the build. Check the whole change against the latest brief. Rerun the checks where they will really run (CI's variables, Linux) as well as on the Mac. Code changed after the review goes back to the reviewer. A second "fix first" on a task or design becomes "to the owner".
## Process
13. **Clear the builder and reviewer between tasks**, and before a fresh final review.
14. **One record per task, one fixed line:** brief versions, review rounds, faults (who found what, and whose), and the cost shown in the builder's and reviewer's panes.
15. **The owner reviews these rules at the end of each plan** (the current one: at its decision step). A rule not used by then is dropped.
