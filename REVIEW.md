# Review checklist

Work down in order and check the whole change; a blocking finding does not end the review. Each numbered section's line is a question; answer it with a command you ran, not with the diff.

## Scope and evidence
- Review against what the brief asked, not against the builder's report.
- What the builder says about its own checks is not evidence. Only commands you run are.
- Stay in scope. A new finding becomes a new task (`docs/guidance/roles.md`, rule 9), unless this change causes it or makes it worse.
- Do not repeat what the gate already enforces. Print that list with `checks/run.sh <repo-dir> --list --block` and check only what it does not cover.

## 1. The brief
- Is every point of the latest brief version in the change, and nothing else?
- Is each stated proof reproducible by you, in a scratch folder, from the commit under review?
- Is the change within the size the owner approved (tasks, new lines, what keeps running: the "Owner's go" line, not the current "Size")? Count it (`git diff --stat <base>..HEAD`). For one task of a larger design, compare the change with its "Task share", and the total so far plus this change with the approved size. Above either one is a finding.
- Does the change duplicate code or add code nothing uses? Name the file that already does it.
- A finding on either needs a concrete case: the lines counted, the file duplicated, the search that found no caller.
- Does the change follow the repo's ADRs, architecture, standards and design pages? A breach is a finding with the page and line.
- An approval lists the ADRs, architecture, standards and design pages checked and the lessons used, or says there are none. Without that list it does not count.

## 2. Does the change work?
- Did the new test fail on the old code and pass on the new?
- Does the happy path pass, and does a deliberately bad input fail with a message that names the problem?
- Is any error path swallowed (`|| true`, `2>/dev/null`, a pipe, a `catch` that logs and goes on)?

## 3. Security
- **Access and grants:** does anything gain a permission, token scope, role, open port or public route? Is each needed, and no wider than needed?
- **Secrets:** can a value reach a log, an error message, an image layer, a build argument or a committed file?
- **Destructive data changes:** can it delete, overwrite or migrate data? Is there a dry run, a backup and a way back?
- **Untrusted input:** does text from a pull request, an issue, a branch name or a user reach a shell, a query or a path unquoted?
- **Which commit:** is what gets built and deployed exactly the commit that was tested, and can an older one replace a newer one?

## 4. Does this check check anything?
- Does the check go red when you break what it guards? Break it and look.
- Does the script run with `set -euo pipefail`, and does a failing command inside a pipe fail the step?
- What happens on an empty value: empty variable, empty list, empty answer from an API?
- Does it test the right commit, not a moved branch or a cached copy?
- Is a skipped or cancelled job counted as a pass?
- Does it run in CI on the same command you ran locally, and is it actually listed to run?
- Does a test pass only because its fixture is wrong, such as a match on the echoed command?

## 5. After
- Does a new rule, file or script have a test, and is that test part of `make test-platform` or the project's CI?
- Is there anything you could not check? Say so in the review, with the reason.
