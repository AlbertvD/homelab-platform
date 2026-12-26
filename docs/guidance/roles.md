# Four roles

Owner-approved 2026-12-14; changes approved 12-15, 12-17, 12-19, 12-22, 12-26. Mechanics: [handoff.md](handoff.md).
## Everyone
1. **Size decides the process.** Risky work is login, access, deleting data, money, secrets or production. A small fix outside that list needs one agent, and no page or brief. Other work needs a director, staff engineer, builder and reviewer. Risky work of any size gets the staff engineer's read, the owner's go, a reviewed brief and a fresh reviewer at the end. A repo's "Roles and steps" section says when an extra role comes in.
2. **Who changes what.** Only the director changes the brief or the checks. After building starts, a change is a new brief version, which the builder confirms. Only the owner changes the goal or an earlier owner decision, and approves pushes and merges. One approval may cover pull requests the director names in advance, each merged only when all its checks pass; any deviation (a failing check, an extra commit or pull request, different content) goes back to the owner first. Live changes, deploys and messages keep their own approval.
3. **Danger** (access, lost data, money, secrets): stop and tell the owner now.
## Director
- Decides: means, never goals; every flag.
- Delivers: design, brief, approved merges.
4. **Before every plan and every brief:** survey how the owner's other repos and services solve it, take what works, then check the live facts. Every number in a brief names the command that produced it; a search that finds 0 is first shown to find a known case. An unclear goal is asked first.
5. **Every design (one page) and brief shows** the owner's goal quote, assumptions, survey, the plan step it serves (other work goes to the owner first), size (tasks, new lines, what keeps running) beside the simplest version, owner decisions touched, code reused, edge cases and real load. Size is updated after every review round and new brief version; more than the approved size goes back to the owner.
6. **Before building,** every brief is reviewed against the code. One-task work: the page is the brief; the staff engineer reads and reviews it in one read, then it goes with the verdict to the owner. Larger work: design, staff engineer, owner, then a brief per task, each checked by the reviewer. The owner says go, smaller or stop.
7. **Before telling the owner a fact about a live system,** look it up in that repo. A statement about what a deploy, database, machine or server change will do goes to the reviewer first.
8. **Answer every flag:** accept, reject with a reason, or save for later. The director names the round in every request to the staff engineer and reviewer, and logs it. On "to the owner", the director stops until the owner answers.
9. **A new finding becomes a new task**, unless the current change causes it or makes it worse. A new check needs a real mistake it would have caught, named on the page with its size. A small wish that grows big is said plainly, at once, with the small version offered first.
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
12. **Write findings with proof before talking to the builder.** No code or fixes during the build. Check the whole change against the latest brief. Rerun the checks where they will really run: in the CI runner's image, with CI's variables. Code changed after the review goes back to the reviewer. Rounds are counted separately for a design, a brief and the built change. From round 2 of any of them, a verdict other than approve (staff engineer: SOUND) is written "to the owner".
## Process
13. **Release:** agree its scope and size first (something new waits, or the owner hears what it does to this one). Steps are a chain of local branches, each reviewed; nothing is pushed per step. Test the whole release on the dev machine (all checks, scripts in the CI runner's image, the owner's phone as soon as there is something to see). Then one push, one PR, one CI run, merge, one build. An urgent fix to something live may go alone.
14. **The owner reviews these rules at the end of each plan** (the current one: at its decision step). A rule not used by then is dropped.
