---
name: live-db-change
description: Use before any change to a live database - a migration, a grant, a policy, a fix to rows - and when writing, rehearsing or running its live steps. Gives the fixed order rehearse, read-only check, copy, change, proof, way back. Not where the repo has its own migrate command, job or migrations page.
---

# Changing a live database

**First read this repo's instruction file.** Its own migrate command, job or migrations page wins: follow that, not this page. Otherwise its section must name where live is, who runs it and with which command. One of the three missing: write no live step, stop and say which. Never guess a host or a command.

The page is the product: one block per step, under each the exact answer to expect. Anything else: stop.

0. **Lessons:** search the OpenBrain lessons, by stack and in plain words, and name what applies (ids, or the searches that found none).
1. **Rehearse** on a database shaped like live (live's schema plus older migrations, made-up rows of every kind), never on live: forward, again, back, forward; `pg_dump` compared at each step. Once stopped halfway. Several migrations: all together, in live order.
2. **Old app, new database:** try the app that runs now on the changed database, per role. Write down what fails until everyone has the new one.
3. **Ask live, read only,** days before and from the machine that will do it: starting state, owner of each table, version that runs, whether its image can still be fetched. Show the owner the rows that will change.
4. **Copy** the rows and the schema that change; compare the row counts.
5. **Change,** only on the owner's go: one file at a time, as the role the section or the file's header names (a new table gets its owner in the file), `lock_timeout` set, `ON_ERROR_STOP=1`. Good is exit 0 AND last line `COMMIT`: a cut-off file also gives exit 0.
6. **Prove** with a read-only question written beforehand, as each role too, and a new table's owner: a REVOKE by the wrong role succeeds and changes nothing.
7. **Way back:** app first or database first, tried in step 1, and what is lost by it.

Done when the last proof matches and the log says so. Copies with personal data: outside every repo, deleted at the end.
