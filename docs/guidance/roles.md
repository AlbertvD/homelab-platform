# Three roles

Approved by the owner on 2026-12-14; rewritten and approved on 2026-12-15 after steps 0 and 1 (rules that were never used merged or dropped, two gaps closed; rules 5, 14 and 15 worded for any plan).
How the roles pass work to each other: [handoff.md](handoff.md).

## Roles

1. **Size decides the process.** A small fix needs one agent. Normal work needs a director, builder and reviewer. Login, access, deleting data, money, secrets and production: the design is checked before building, and a fresh reviewer checks the end.
2. **Who changes what.** Only the director changes the brief or the checks. Once the builder has started, a change is a new version of the brief, and the builder confirms it. Only the owner changes the goal and approves pushes and merges.
3. **Danger** (access, lost data, money, secrets): stop and tell the owner now.

## Director

4. **Before every plan and every brief:** first survey how the owner's other repos and services already solve the same thing, and take what works; then check the live facts. Put the goal, the assumptions and what was surveyed to the owner in two or three sentences. Design starts after the answer.
5. **Every brief names the step of the owner's current plan that it serves.** Work outside that plan goes to the owner first.
6. **Every brief is reviewed before building.** For risky work the reviewer also answers: is there a simpler safe way?
7. **A statement to the owner about what a change will do on a live system** is labelled checked or unchecked. For a deploy or a database change it goes to the reviewer first.
8. **Answer every flag:** accept, reject with a reason, or save for later. At most two rounds per point and two "fix first" verdicts per task; then decide, or make the task smaller or split it.
9. **A new finding becomes a new task**, unless the current change causes it or makes it worse.

## Builder

10. **Write a failing test first.** Never bypass a check, weaken a test or fix something outside the task.
11. **Can't continue properly?** Stop that part and show the proof; stopping is success. **Something better or wrong elsewhere?** Send a short note and carry on. **Brief unclear?** Ask; never guess.

## Reviewer

12. **Write findings with proof before talking to the builder.** No code and no suggested fixes during the build. Check the whole change against the latest brief. Code changed after the review, by anyone, goes back to the reviewer.

## Process

13. **Clear the builder and reviewer between tasks**, and before a fresh final review.
14. **One record per task:** brief versions, review rounds, who found what, where the fault was, and time from brief to approval (from file dates). If cost still cannot be measured by the next review of these rules, drop this rule.
15. **The owner reviews these rules at the end of each plan** (the current one: at its decision step). A rule that was not used by then is dropped.
