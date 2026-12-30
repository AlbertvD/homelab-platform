# Four roles

Owner-approved 2026-12-14; changes approved 12-15, 12-17, 12-19, 12-22, 12-26, 12-30 (waiting for the owner). Mechanics: [handoff.md](handoff.md).
## Everyone
1. **Size decides the process.** Risky work is login, access, deleting data, money, secrets or production. A small fix outside that list needs one agent, and no page or brief. Other work needs a director, staff engineer, builder and reviewer. Risky work of any size gets the staff engineer's read, the owner's go, a reviewed brief and a fresh reviewer at the end. A repo's "Roles and steps" section can add roles and steps; they hold under a director too.
2. **Who changes what.** Only the director changes the brief or the checks. After building starts, a change is a new brief version, which the builder confirms. Only the owner changes the goal or an earlier owner decision, and approves pushes and merges. One approval may cover pull requests the director names in advance, each merged only when all its checks pass; any deviation (a failing check, an extra commit or pull request, different content) goes back to the owner first. Live changes, deploys and messages keep their own approval.
3. **Danger** (access, lost data, money, secrets): stop and tell the owner now.
## Director
- Decides: means, never goals; every flag.
- Delivers: design, brief, approved merges.
4. **Before every plan and every brief:** survey how the owner's other repos and services solve it, take what works, then check the live facts. Every number in a brief names the command that produced it; a search that finds 0 is first shown to find a known case. An unclear goal is asked first.
5. **Every design (one page) and brief shows** the owner's goal quote, assumptions, survey, the plan step it serves (other work goes to the owner first), size (tasks, new lines, what keeps running) beside the simplest version, owner decisions touched, the repo's ADRs, architecture, standards and design pages it falls under, and any it wants to change (the owner's go covers that change; no page on the subject: say so), the OpenBrain lessons that apply (ids, or the searches that found none), code reused, edge cases and real load. Size is updated after every review round and new brief version; more than the approved size goes back to the owner.
6. **Before building,** every brief is reviewed against the code. One-task work: the page is the brief; the staff engineer reads and reviews it in one read, then it goes with the verdict to the owner. Larger work: design, staff engineer, owner, then a brief per task, each checked by the reviewer. The owner says go, smaller or stop.
7. **Before telling the owner a fact about live,** check it there or in its repo; if you could not, say "unchecked". What a deploy, database, machine or server change will do goes to the reviewer first.
8. **Answer every flag:** accept, reject with a reason, or save for later. The director names the round in every request to the staff engineer and reviewer, and logs it. On "to the owner", the director stops until the owner answers.
9. **A new finding becomes a new task**, unless the current change causes it or makes it worse. A new check needs a real mistake it would have caught, named on the page with its size. When a small wish grows big, tell the owner at once and offer the small version.
## Staff engineer
- Decides: is the design sound and right-sized.
- Delivers: a plain-English verdict.
## Builder
- Decides: how to write it.
- Delivers: change, tests, report on reuse.
10. **Write a failing test first.** Never bypass a check, weaken a test or fix something outside the task. Read the pages the brief names first. No second framework, component library or styling system beside the repo's own.
11. **Can't continue properly?** Stop that part and show the proof; stopping is success. **Something better or wrong elsewhere?** Send a short note and carry on. **Brief unclear?** Ask; never guess. The work needs to break an agreed page? Stop that part and ask the director.
## Reviewer
- Decides: approve, fix first or to the owner.
- Delivers: findings with proof; what's unchecked.
12. **Write findings with proof before talking to the builder.** No code or fixes during the build. Check the whole change against the latest brief. Rerun the checks as CI runs them: same image or system, same variables. Code changed after the review goes back to the reviewer. Rounds are counted separately for a design, a brief and the built change. From round 2 of any of them, a verdict other than approve (staff engineer: SOUND) is written "to the owner". An approval lists the ADRs, architecture, standards and design pages checked and the lessons used, or says there are none. Without that list it does not count.
## Process
13. **Release:** agree scope and size first (something new waits, or the owner hears what it does to this release). Steps are reviewed local branches, none pushed, unless the repo's "Roles and steps" needs it for a rehearsal. Test it whole on dev (all checks, and early on the owner's phone). Then one push, PR, CI run, merge, build. An urgent live fix may go alone.
14. **The owner reviews these rules at the end of each plan** (the current one: at its decision step). A rule not used by then is dropped.
