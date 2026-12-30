# <ID> review (reviewer, <model>, <fresh after /clear | round N>)

Checked against brief version <N> (the latest wins) and the diff <base>..<head> in <worktree>.
I read: <files>. I did not read: <the builder's report, earlier reviews>.

## Verdict: <approve | fix first | to the owner>
<From round 2 (the director names it), anything but approve is "to the owner" (roles rule 12).>

## Checked against
<The ADRs, architecture, standards and design pages checked and the lessons used, or "none". An approval without this list does not count (roles rule 12).>

## Findings
| # | Severity | Where (file:line) | Finding and proof |
|---|---|---|---|
| 1 | <blocking | major | minor | nit> | <path:line> | <What is wrong, then the command you ran and its output.> |

Severity: blocking = wrong or unsafe as built; major = a stated brief point not met; minor = works but weak; nit = style.

## Brief points
| Brief point | Where | Result |
|---|---|---|
| <1> | <path:line> | <met / not met, with the proof you ran> |

## Proof I ran myself
<Commands and output, in a scratch folder. For anything that guards something: feed it bad input and show it fail.>

## What I could not check
- <Needs a live system, a secret, a real run.>

<approve | fix first | to the owner>: <this file's path>
