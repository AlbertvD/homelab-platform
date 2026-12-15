# Three roles

Approved by the owner on 2026-12-14; rules 2 and 8 extended, and 12 to 17 added, the same day. Being tried in steps 0 and 1; afterwards rules that were not used are dropped.

1. **Roles:** a small fix needs one agent. Normal work needs a director, builder and reviewer, with one review. Login, access, deleting data, money, secrets and production get the full process: the design is checked first (rule 14) and a fresh reviewer checks the end.
2. Only the director changes the brief or the checks. Once the builder has started, the brief is frozen: a change is sent as a new version, and the builder confirms it. Only the owner changes the goal and approves pushes and merges.
3. **Danger** (access, lost data, money, secrets): stop everything and tell the owner now.
4. **Builder:** write a failing test first. Never bypass a check, weaken a test or fix something outside the task.
5. **Can't continue properly?** For example a wrong brief, a broken `main` or a check in the way. Stop that part and show the director the proof. Stopping like this is success.
6. **Can continue, but see something better or wrong elsewhere?** Send the director a short note and carry on.
7. Ask the director what the brief means. Ask the reviewer whether a test proves something. Never guess; if there's no answer after ten minutes, tell the owner.
8. **Reviewer:** write down findings with proof before talking to the builder. Don't write code or suggest solutions during the build. Check the whole change against the latest brief. Code that anyone changes after the review, including the director, goes back to the reviewer.
9. At most two exchanges per point, then the director decides. A finding is only dropped with proof.
10. **Director:** answer every flag: accept, reject with a reason, or save for later. Log flags, decisions and changes to the brief.
11. A flag marked **"for the owner"** is always shown to the owner, unchanged.

Added after the first two larger tasks, where most rework came from the briefs and not from the code:

12. **Before every brief** the director checks the live facts and puts the goal and the assumptions to the owner in two or three sentences. Design starts after the answer.
13. **A new finding becomes a new task**, unless the current change causes it or makes it worse. Danger (rule 3) is still reported at once.
14. **Risky work: the reviewer checks the design before it is built**, and always answers: is there a simpler safe way?
15. **After two "fix first" verdicts on one task the director stops**, and makes the design smaller or splits it. A third round on the same design needs a written reason.
16. **Clear the builder and reviewer between tasks**, once their report or review is saved. Not within a task, except before the fresh final review.
17. **Keep a record per task:** versions of the brief, review rounds, time from brief to approval, who found what, and where the fault was (brief, code or facts). Use it to judge whether the roles are worth their cost.
