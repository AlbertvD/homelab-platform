# The gate

`gate.yml` is a reusable workflow. An app repo calls it at one pinned commit and makes its image job wait for it.
It runs seven checks in three jobs that always run, side by side. A job is green only when every check of its group
that the policy turns on ran and passed, so `needs:` on the call means all of them.

| Job | Checks, in order | Time limit for the job |
|---|---|---|
| `small` | C1, C2, C7, C8, then C3 (it runs the repo's SQL in a throwaway database); one failed check does not stop the next | 25 min |
| `dberrors` | C6 alone (it loads the app's own TypeScript) | 10 min |
| `build` | C5 alone (it runs repo code) | 20 min |

A check that hangs in `small` ends that job at its limit: the checks after it do not run and there is no results table,
and the job is red.

| Check | Id | What it does |
|---|---|---|
| C1 secrets | `secrets` | gitleaks over the full history, the platform's rules plus five extra key shapes |
| C2 destructive operations | `destructive` | scans the current content of configured paths for `DROP TABLE`, `rm -rf /`, force pushes and the like |
| C5 typecheck, tests, build | `build` | the lockfile's TypeScript, then the configured commands, with node and bun fetched and verified |
| C6 database errors may not be ignored | `dberrors` | the repo's own TypeScript reads the types of `@supabase/*` and judges every database result: its `error` must be handled (see "C6" below). Own job: pinned node and bun, frozen `--ignore-scripts` install (bun or npm, see `root` below), no repo command |
| C7 controls come from the component library | `controls` | scans the current content of configured paths for hand-built controls (`<button>`, `<input>`, `<select>`, `<textarea>`, a handler or `role="button"` on another lowercase tag, `createElement` of those, any `.jsx`) |
| C3 database access | `access` | the repo's migrations are applied to a throwaway Postgres 15 (a pinned build, started as the job user on a unix socket: no Docker, no sudo) and the **applied end state** is judged from the catalog: RLS, policies, grants to `anon`/PUBLIC, `SECURITY DEFINER`, views, public storage buckets (see "C3" below) |
| C8 rules equal the platform's | `rules` | only for a repo that opts in (`checks.rules`): `.claude/rules/platform/` holds exactly the platform's `templates/rules` at the gate's own commit, as committed files (see "C8" below). Reads git objects only: no repo code, no tool fetch |

## Connect an app repo

```yaml
name: CI
on:
  push:
    branches: [main]
  pull_request:
  workflow_dispatch:        # start a release by hand, on main

jobs:
  gate:
    uses: AlbertvD/homelab-platform/.github/workflows/gate.yml@<full 40-character commit id> # <version>
    with:
      runner: ci-plain        # exactly one label; see "Runner" below

  image:
    needs: gate
    if: (github.event_name == 'push' || github.event_name == 'workflow_dispatch') && github.ref == 'refs/heads/main' && needs.gate.result == 'success'
    runs-on: ci-plain
    steps:
      - run: echo "build and push the image here"
```

**A manual start** is accepted only on the default branch, and only when the run's commit is the branch's newest one.
"Newest" means at the moment a job checks out: if the branch moves during the run, a job that starts later is red, so
start a new one. "Re-run" on an old manual start keeps its old commit and is refused too. The gate cannot see a move
after its jobs: an image job that can be started by hand must check for itself, just before it publishes, that its commit is still the tip of the default branch.

**Start with the policy, then the workflow.** The gate reads the policy from the default branch (see "Which policy
applies"), so a pull request that adds `platform.config.json` is judged by a base that has none and cannot go green.
Open and merge a first pull request with only the policy files (`platform.config.json`, and if the first local run
needs them `.gitleaksignore` and `platform-old-cases/`; try them with `checks/run.sh <repo> --policy-ref <branch>`).
Cut the second pull request, with the workflow, from the default branch **after** that merge: a re-run of a pull
request run keeps its old base commit and stays red, only a new push picks up the merged policy.

Rules for the caller side (they are what makes "only a commit that passed can deploy" true):

- Triggers are `push`, `pull_request` and `workflow_dispatch`. The gate refuses every other event (exit 2), `pull_request_target` and `schedule` among them: with `pull_request_target` the checkout takes the base, so a green run would say nothing about the PR's code. A push trigger is for the default branch only: a push to another ref is refused too.
- Pin `uses:` to a full commit id, never a branch or a tag you do not control.
- Do not pass `secrets:` and never `secrets: inherit`. The gate needs no secret; the platform is public.
- The image job has `needs: gate`. Its `if:` is either absent or contains `needs.gate.result == 'success'`. Never
  `always()`, `!failure()` or `!cancelled()` on their own: a skipped gate would then let the image build.
- The image job is in the same workflow as the `gate` call. No `workflow_run` hand-over, and no `paths-ignore` on the
  push trigger (a push that skips the workflow skips the gate).
- `needs: gate` means the whole called workflow: all three jobs. If one fails, is cancelled or is skipped by an
  error, the caller job is not `success`.
- Deploy from the default branch only, on a push or a manual start. A pull request runs the gate and builds nothing.

### One check as a step

A repo that needs only one check can run it as a step of a job it already has, instead of calling `gate.yml`:
homelab-configs and learning-indonesian run C6 this way. In that job, check out the repo with `fetch-depth: 0` (a pull
request's policy comes from its base commit), check out this repo at a full commit id into `.platform` with
`persist-credentials: false`, then run `bash .platform/checks/gate-run.sh dberrors . --event-file "$GITHUB_EVENT_PATH"`.
Put it before any step that runs the repo's code, which could change `.platform`, and remove `.platform` after it if
lint or tests would read it. The policy rules below hold as for the gate: a schedule, or a manual start off the default
branch, is refused, so give the step an `if:` for a job that also runs then. The image job must `needs:` this job.
A step that an `if:` skips is green, and so is a check the policy turns off.

### Runner

`runner` is required and is **one label**: letters, digits, `.`, `_`, `-`, starting with a letter or digit. The first
step of the workflow refuses an empty value, `self-hosted` (any case), anything containing `master-docker`, and
anything with a comma, bracket, space or quote (exit 2, red). Reason: a bare `self-hosted` or a list can be taken by
any machine, and `master-docker` is not a gate runner. The refusal runs on the runner it judges, so a label that never
schedules just waits; the message is for labels that do.

Renovate pull requests can use hosted runners and everything else the CI machine:

```yaml
      runner: ${{ startsWith(github.head_ref, 'renovate/') && 'ubuntu-latest' || 'ci-plain' }}
```

## Which policy applies

Policy is `platform.config.json`, `.gitleaksignore` and `platform-old-cases/`. It is read from the default branch's
side, never from the branch under test (`checks/policy.sh`):

| Event | Policy comes from |
|---|---|
| push to the default branch | the pushed commit |
| pull request into the default branch | the PR's base commit |
| manual start on the default branch at its newest commit | that commit |
| anything else (another branch, a PR into another base, `pull_request_target`, a schedule, a manual start elsewhere) | none: the run is refused, exit 2 |
| a local run (`checks/run.sh`) | the tip of the default branch |

In CI the checked-out commit must be the run's (`GITHUB_SHA`) on every event. A manual start checks out the default
branch by name, and that commit, `GITHUB_SHA` and `origin/<default>` must be equal. Each job reads the
policy once, from the same commit. A check that the policy turns off prints `<check>: off by policy`. The others run
with `--must-run`, so a check that finds itself off is exit 2, never a quiet skip.

**A merged `off`, old case or allowlist entry applies from that push on the default branch (the pushed commit is the
policy).** The guards are the red pull-request run and the top-of-summary rows below, which are printed again on the
push run. A manual start has nothing to compare with, so its summary lists no changed files.

### `platform.config.json`

```json
{
  "version": 1,
  "summary_paths": ["docs/**"],
  "checks": {
    "secrets":     { "mode": "enforce", "allow": [] },
    "destructive": { "mode": "enforce", "paths": ["supabase/migrations/**", "**/*.sql"], "exclude": [{ "glob": "fixtures/**", "reason": "test data" }] },
    "build":       { "mode": "enforce", "commands": ["bun run typecheck", "bun run test"], "projects": [], "not_projects": [], "tests": { "runner": "vitest" } },
    "controls":    { "mode": "enforce", "paths": ["src/**"], "exclude": [{ "glob": "src/components/ui/**", "reason": "the component library itself" }], "replacements": { "button": "use <Button> from components/ui" } },
    "dberrors":    { "mode": "enforce", "projects": ["tsconfig.json"], "paths": ["src/**"], "exclude": [{ "glob": "**/*.test.ts", "reason": "tests" }], "handlers": [] },
    "rules":       { "mode": "enforce" },
    "access":      { "mode": "enforce", "schemas": ["public"], "twice_from": "20261214", "known": [{ "rule": "3", "object": "public.polls#anon:SELECT", "reason": "fixed in the follow-up task" }] }
  }
}
```

- `mode` is `enforce` or `off`. `off` needs a non-empty `reason`. There is no other mode.
- Unknown keys anywhere, a duplicate key, a boolean `version`: exit 2.
- `checks.controls` (C7) is **optional**: absent means off with the reason "not configured" (a required key would
  make the pull request that bumps the pin and adds the key unable to go green). `enforce` needs `paths`, written as
  **directory globs** (`src/**`, never `src/**/*.tsx`): the check picks the extensions itself, so `.jsx` cannot slip
  past a glob. `exclude` entries need a reason; `replacements` (optional) is a short text per tag shown in the message.
- `checks.dberrors` (C6) is **optional** in the same way (absent = off, "not configured"). `enforce` needs `paths`
  (directory globs, as C7) and `projects` (the tsconfig files its programs are built from; a solution file with
  `references` is followed with the same resolution C5 uses). `exclude` entries need a reason and are printed in
  the run. `handlers` (optional) lists function names that may receive a result and are trusted to handle it.
  `notifiers` (optional, default none) lists call names that tell the user (`[{"name": "toast", "reason": "..."}]`,
  each with a reason, printed in the run): a call to one inside an `if (error)` branch counts as handling it.
  `root` (default `.`) is the folder holding `package.json` and the lockfile (`projects` and `paths` stay repo-relative;
  a link or a way out of the repo is exit 2). `bun.lock` installs with bun, else `package-lock.json` with `npm ci` (the
  pinned node's npm), both `--ignore-scripts`. Both files: `bun.lock` wins at the repo root, a set `root` is exit 2.
  An `npm-shrinkwrap.json` there is exit 2, alone or beside another lockfile (npm would prefer it).
- `checks.rules` (C8) is **optional** (absent = off, "not configured"; a branch cannot switch it on or off for itself,
  the policy comes from the default branch). Only `mode` (`enforce` or `off`) and, for `off`, `reason`. Opting in
  means the repo has installed the rule files (next section).
- `checks.access` (C3) is **optional** (absent = off, "not configured"; the policy comes from the default branch, so a branch
  cannot list its own cases). `enforce` needs `schemas` (the exposed schemas, e.g. `["public"]`; **required**, and
  `supabase/config.toml` is never read, so a branch cannot narrow what is checked); optional: `migrations` (default
  `supabase/migrations`), `twice_from` (a file-name prefix such as `20261214`: migrations whose
  name sorts at or after it are applied a second time, see C3 below) and `known` (a list of `{rule, object, reason}`,
  `rule` the string `"1"` to `"8"`, `object` the key the check prints before a finding, `reason` mandatory; rule 9 cannot
  be listed).
- `summary_paths` (optional) only **adds** globs to the list the top of the summary watches.
- `checks.secrets.allow` entries have exactly `reason`, `rules` (rule ids) and `commits` (full 40-character ids).
  They hide those rules in those commits only.

### Old cases and allowlist entries

- C1: a reviewed false positive goes in `.gitleaksignore` as the **full** fingerprint `commit:file:rule:line` with a
  `# reason` line directly above. A commit-less `file:rule:line` is refused (it would hide every later secret at that
  place). While any old case is listed, a path containing `:` anywhere in the scanned history is refused (rename it).
- C2: `platform-old-cases/destructive.txt`, or a `destructive-ok: <reason>` marker on the statement.
- C7: `platform-old-cases/controls.txt` (`file<TAB>count<TAB>reason<TAB>text`; the text is the opening tag with
  whitespace collapsed; the failure message prints the whole text on a `key (copy into ...)` line), or a `controls-ok: <reason>` marker in a
  comment-only line (`//` or `{/* */}`) directly above the tag, in a comment trailing on the tag's first line (as in
  C2), or in a comment inside the opening tag. A marker in a string, or without a reason, does not allow it. A `//` in
  visible JSX text on the tag's line reads as a comment (as in C2), so a marker written there allows the tag; the
  run summary lists every added `controls-ok:` line for the reviewer.
- C6: `platform-old-cases/dberrors.txt` (`file<TAB>count<TAB>reason<TAB>key`; key = `<function>: <chain with the table
  literal>: <form>`, e.g. `saveItem: from('items').delete: bare-await`; the failure message prints the full key
  to copy), or a `db-error-ok: <reason>` marker in a comment-only line directly above the **first line of the
  statement**, or trailing on that line. One marker allows every unhandled site of that statement. The run lists
  every marker it finds and the run summary lists every added one.
- C3: `checks.access.known` in `platform.config.json`, one entry per finding with a reason (the same file is the policy:
  it is read from the default branch, so a pull request cannot add its own). The key is exactly what the run prints
  before `: rule N:`, e.g. `public.polls#anon:SELECT`, `public.polls#Family members can view polls`,
  `storage.buckets#recipe-photos`. An entry that matches no finding any more is printed as a note: remove it.
- They apply **after merge**. A commit id names a commit: after a squash or rebase merge the id changes. Order:
  merge the pull request, then list the id the secret has **on the default branch** in a follow-up commit.
- A pull request cannot list its own: the branch's copy of these files is not read.

## What each result means

Each job ends with a table of its checks (`passed`, `VIOLATION`, `COULD NOT CHECK`, `off by policy`), in the log and in
the run summary.

| Job result | Meaning |
|---|---|
| green | every check of its group that the policy turns on ran and passed |
| green with a "0 checks ran" warning (`small` only) | the policy switched all seven checks off, with reasons; nothing was checked |
| red | a check failed, could not run or did not finish, the job was cancelled or timed out, the config is invalid, or the event or runner label is refused |

Job exit codes: **0** passed, **1** a violation (fix the code), **2** could not check (tool, config, network, runner
image, a refused event or runner label). 2 wins over 1, and both block.

### Top of the run summary

Written by the `small` job before its first check; this step runs no code from the repository. It shows the policy commit, each check's mode and
reason, C2 paths, C5 commands, the sizes of the old-case lists, and:

- every changed file in the watched list: `package.json`, lockfiles, `bunfig.toml`, `.npmrc`, `tsconfig*.json`,
  `.gitattributes` (any directory), anything under `node_modules`, and at the root `platform.config.json`,
  `.gitleaksignore`, `.gitleaks.toml`, `platform-old-cases/**`, `.github/workflows/**`, `.husky/**`, plus
  `summary_paths`. Excluded places (the component library, tests) are worth listing there: a new file in them then
  shows at the top of the summary instead of passing unseen;
- every added line holding `destructive-ok:`, `controls-ok:` or `@ts-nocheck`;
- "COULD NOT COMPARE" when there is no usable base (new branch, unknown or rewritten previous tip). It is never an
  empty list.

Branch text is shown only inside fenced blocks, escaped and capped, and never in the job log.

## Stated limits

These are not closed; the gate says so on every run or here.

- **The branch's own workflow.** On a pull request the caller's workflow file is the branch's: it can re-pin the gate
  to an older commit, drop `needs: gate` or choose `runner`. The gate cannot stop that. The `.github/workflows/**`
  row at the top of the summary is the guard. The same goes for the **lockfile's TypeScript**: C5 uses the typescript
  the branch's lockfile installs (install scripts are not run). Both are covered only by the summary rows.
- **C1.** Content git treats as binary (a NUL byte, UTF-16 text) is not scanned. Content inside compressed or
  committed git objects (a committed `.git` directory, archives) is not scanned. A secret in a shape no rule knows is
  not found; a `re_` key made only of letters and `_` is read as an identifier. gitleaks reads the full history of the
  checked-out commit, not other branches.
- **C2.** A text scan: `rm -rf -- /`, SQL built by concatenation, operations behind another tool or a variable, and
  anything outside the configured paths are not detected; shell files are checked per logical line.
- **C7.** A text scan with one tag reader. Not detected: a capitalised component with a handler (`<Card onClick>`),
  a namespaced tag (`<motion.button>`), a handler spread in as `{...props}`, a role set through a variable, anything
  outside `paths`. Comments and strings are **matched** (a `<button>` in a comment is a hit) because stripping them
  safely in TSX is not cheap and a wrong strip hides code. A regex literal holding a brace, or a quote the reader
  cannot follow, can hide a handler on a non-control tag (raw controls are still counted). `<input type="hidden">`
  written as a literal is exempt. A `controls-ok:` marker can be added by a branch for itself, as in C2: the summary
  row lists every added one.
- **C6.** It proves that `error` is read where a database result is judged, not that the user is told. A handler
  named in `handlers` counts as handled. The branch of `if (error)` is handled only if it does at least one of: throws;
  returns a value that contains `error` (`return { error }` included); calls something with `error`, or an expression
  reading it such as `error.message`, as an argument; calls a name listed in `notifiers`. `return <call>` counts as
  `<call>; return`. So a `logger.*(error)` that only logs, or any call that receives `error` and ignores it, is a
  false green (printed on every run), and `toast('failed')` or `setLoading(false)` without `error`, not in `notifiers`,
  is not handled. A read of `error` inside that branch counts only as a throw, a returned value or a call
  argument (`const m = error` and `last = error` do not). A read of `error` outside an `if (error)` branch (for
  example `failed: !!error` passed into state) counts as handled. A thrown
  error is only visible if the app has a global handler (an error boundary and an `unhandledrejection` handler).
  *Sites* are judged by type: a call whose signature is declared in `node_modules/@supabase/*` and whose awaited type
  has an `error` field (postgrest, `.rpc()`, auth including `getSession`, storage, functions), at the top of its
  chain; plus every `await`, `.then` or `Promise.all` element whose awaited type is declared in `@supabase/*`, wherever
  the called function is declared (a repo wrapper). A call named `from` or `rpc` that returns `any` (a repo-declared
  client interface) is judged by name and counted in every run ("N sites judged by name"). *Handled* means: `error`
  is read in an expression that is not only a `console.*` argument; or `throwOnError()` is in the chain; or the
  result is returned; or it is passed to a configured handler; per element for `Promise.all`; stored results, aliases
  and `res.error` are followed. **Not handled:** no `error` read, an empty `if (error) {}`, a branch that only logs, a
  branch that only returns (`if (error) return null`), a branch that does none of the four things above (forms
  `no-handling` and `return-only`), a bare `await` (also inside `try/catch`: the database client
  does not throw), a `.then` without `error`. Exit 2 (never "0 drops") when no `@supabase` types are found, when a file
  in `paths` is in no program of `projects`, or when 0 sites are found. Not detected: an error read only to skip a
  step (`if (!err) {...}` with no else), what a caller does with a returned result, a handler that is not in `handlers`,
  untyped clients beyond the by-name fallback, a builder stored and never awaited, JavaScript
  files, Deno edge functions with URL imports, anything outside `paths`. `Promise.allSettled`: every element
  is flagged `other`, so only a `db-error-ok:` marker allows it. The TypeScript is the one the repo's lockfile
  installs (frozen, `--ignore-scripts`, same trust as C5); it is the only repo code C6 runs, and it runs before
  anything else from the repo (C6 runs no command from the repo).
- **C8.** It compares **committed** files (git objects at HEAD, read under a clean environment), so an uncommitted
  edit of a rule file is not seen, and a line-ending filter in the repo's `.gitattributes` cannot make the check see other bytes than
  the committed ones. What an agent *reads* can still differ, so C8 is also red when `.gitattributes` sets
  `working-tree-encoding`, `filter` or `ident` on a file in the folder (plain `eol` is allowed). It is also red for a path that case-folds to `.claude`, `.claude/rules` or `.claude/rules/platform` without being it (on a case-insensitive disk it lands in the same folder and loads as a rule), and for a committed `.claude/settings.json` or `settings.local.json` (found by case-folded name, so `.claude/Settings.json` counts) that has **any** `claudeMdExcludes` entry: Claude Code says only that those patterns are matched "against absolute file paths using glob syntax", so no entry can be judged safe. A repo that really needs one uses the uncommitted local layer. A symlinked settings file, invalid JSON, or an entry that is not a string is exit 2. **C8 proves the files are present and not excluded at the project layer; user, local (uncommitted) and managed settings, and a repo rule that overrides, are not visible.** Settings files in subfolders (e.g. `src/.claude/settings.json`) are not checked; they apply only when Claude starts in that folder. It proves the rule *text* is the platform's, not that anyone follows it: the "enforced by" claims in the
  rules are checked only for the existence of the check id (`tests/platform/test-rules-claims.py`). Byte equality
  leaves no room for a per-repo value in a platform file (a different `paths:`, a repo's own folder names); such a
  rule needs a repo-owned sibling file or, later, a rendered template (see `docs/later.md`, C3).
- **C5.** The commands run as the same user as the check, so a command can make **later** C5 commands pass (a
  background process, files the next command trusts, system tools that user may write). Where that user has sudo
  (ubuntu-latest) or is root, a command can make the **whole C5 job** pass. Isolation is per job, not per
  command. Tools (node, bun, gitleaks) are fetched with pinned checksums and re-verified between commands.
  **Tests that test nothing:** with `checks.build.tests = {"runner": "vitest"}` (read from the default branch) C5
  runs the repo's vitest itself with its own flags and reporter, before the configured commands: no test run, or a
  test without an assertion, or a passed `test.fails`, is red. The result is a per-run exit code from a reporter the
  check writes and verifies; vitest exit 0 means the reporter did not run (could not check). Code that runs inside
  vitest (a config plugin, a `globalSetup`) can still change any result: the target is mistakes and config changes,
  not a hostile branch. The reporter forces the assertion rule on every vitest project (`test.projects` included);
  a test API it does not recognise is could not check (2). "A test without an assertion" means without an
  `expect()` call: `expect(x)` with no matcher counts. In `test.concurrent` tests the global `expect` shares one
  counter, so a zero-assertion concurrent test can pass on another test's count (use the context `expect`; not
  closable from the reporter). Not checked: whether tests catch breaks, or a branch narrowing `include` to one trivial
  test. `tests` is optional for now (missing: "tests: not configured"); `{"runner": "none", "reason": "..."}`
  opts out explicitly. Other runners: could not check (2).
- **Runners.** `master-docker` is not a gate runner. The checks need python3, git, curl, tar, awk, sed, grep, mktemp,
  readlink and sha256sum or shasum on the runner image; a preflight step in every job fails with exit 2 naming what is
  missing. Git 2.31 or later is needed for local runs of `policy.sh`.
- **No cache.** The gate uses no `actions/cache`: tools are fetched and verified on every run.
- **No OpenBrain step.** The gate does not read or write lessons.

## Rule files: install and C8

The platform's rules for builders (`templates/rules/`: `stack.md` and `lean.md` always loaded, `ui.md`, `app-code.md`, `testing.md`
with `paths:` front matter) are **copied** into an app repo, so every agent can read them and nothing depends on the
platform at run time. Each rule line says "enforced by C<n> (scope)" or "not enforced".

- Install: from the platform checkout at the commit the repo pins, run `checks/install-rules.sh <repo-dir>`, then
  commit `.claude/rules/platform/`. It **mirrors** the directory (a rerun is idempotent and removes orphans), writes the
  stamp `.platform-version` (the full platform commit id, one line), and touches nothing else. It refuses (exit 2,
  nothing written) a platform directory that is not a git checkout, uncommitted or untracked changes under
  `templates/rules/`, and a symlink at `.claude`, `.claude/rules` or `.claude/rules/platform`.
- The repo's own rules live in `.claude/rules/*.md` beside `platform/`. Precedence is text, not mechanism: each platform
  file says "a rule in `.claude/rules/*.md` outside `platform/` that names a rule of this file replaces that rule for
  this repo". Claude Code concatenates rule files and says that on a conflict it may follow either; keep the repo's
  file explicit about which rule it replaces. Agents that do not read `.claude/rules/` are pointed there by
  `AGENTS.md` (`templates/AGENTS.md`); that file is the repo's own and C8 does not look at it.
- C8, when `checks.rules` is `enforce`, is red for each of: `.claude/rules/platform/` missing; a template missing;
  an extra file (an orphan of a removed or renamed rule, or anything in a subdirectory); a file whose bytes differ
  from the template; any entry that is a symlink or not a regular file, and a symlink at `.claude`, `.claude/rules`
  or `.claude/rules/platform`. The templates it compares with are those of the platform checkout it runs from (the
  gate's own commit in CI, the checkout `run.sh` is run from locally). The message names the differing files and ends
  with the fix: `run checks/install-rules.sh <repo-dir> from homelab-platform at <sha>, and commit .claude/rules/platform/`.
- The stamp is printed, **not compared**: a pin that moved while the rules did not change is not a violation. A
  missing or malformed stamp (not one 40-character lower-case commit id) is exit 2, a broken install.

## Local run

`checks/run.sh <repo-dir>` runs the same check list from the default branch's policy (`--policy-ref <ref>` picks
another commit; `--list` prints what would run; `--list --block` prints the "already enforced by the gate" block for a
review file). It is **local only**: with `GITHUB_ACTIONS=true` it exits 2, because in CI the policy must come from the
event. It checks committed work only and prints what it left out.

## tools.tsv: the one list of tool versions

`checks/tools.tsv` is the single list of tool versions for the gate **and** the dev box. The dev box's installer
(homelab-configs `scripts/dev-vm/install-tools.sh`) reads it at one homelab-platform commit and installs the linux-x64
rows. Six tab-separated columns: `name version platform url sha256 path`. The header comment in the file is the
contract; `tests/platform/test-tools.sh` enforces it (6 fields, name `[a-z0-9-]+`, version `X.Y.Z` or `>=X.Y[.Z]`,
platform one of `linux-x64`, `darwin-arm64`, `pypi-linux-x64`, `system`, an `https://` url and 64-hex sha256, no
duplicate name and platform).

Three kinds of row:

- **Download rows** (`linux-x64`, `darwin-arm64`): an archive, its sha256, the binary's path inside it.
  `checks/fetch-tool.sh` reads them. gitleaks, node, bun.
- **`pypi-linux-x64`** (semgrep): one `manylinux_*_x86_64` wheel on `files.pythonhosted.org` and its sha256. Column 6 is the
  repo path of the lock file, `checks/semgrep-requirements.txt`. The lock is made with
  `uv pip compile --generate-hashes --only-binary :all: --python-platform x86_64-manylinux_2_34 --python-version 3.13`,
  pins `semgrep==<row version>` and lists the row's wheel sha256 among semgrep's hashes (a test and
  `checks/install-semgrep.sh` both refuse otherwise). Install with
  `pip install --require-hashes --no-deps --only-binary :all: -r <lock>` (or `uv pip install` with the same flags), on
  Python 3.13, Linux x86_64 with glibc at least the wheel's tag. `checks/install-semgrep.sh <venv>` does exactly that and
  stops with a clear message on another architecture or an older glibc. The workflows (`semgrep.yml`, `platform-ci.yml`)
  call it after pinning Python 3.13 and put only its last line (`<venv>/exposed`, symlinks to `semgrep` and `pysemgrep`) on `GITHUB_PATH`, never `<venv>/bin`, whose `python3` would shadow the system one; the dev-box installer links the same two. `semgrep.yml` reads the `.platform` checkout, not the caller's repo.
  Limit: this row is linux-x64 on purpose. Every package, not only semgrep, is hash-checked; a package without a wheel
  for the Python in use fails the install rather than being built.
- **`system`** (git): check only, the OS installs it. A version starting with `>=` is a minimum, url, sha256 and path
  are `-`. The git row is the lowest git that C1 is tested on: C1 gives every `git` call on its scan copy an empty
  attribute source (`GIT_ATTR_SOURCE`, git 2.41) so committed `.gitattributes` cannot hide a diff (gits 2.43 to 2.45.2 read
  them from HEAD in a bare repo). Below the row, C1 says "could not check". The git checked is the `/usr/bin` git that C1
  runs (`clean_env git --version`), not the caller's PATH git.

A change to the format or to the lock rules lands in both repos: homelab-configs picks the new homelab-platform commit
through its `platform-commit` file.

## C3 database access

`checks/access.sh` applies the repo's migrations (`supabase/migrations/NNN_name.sql`, in file-name order, as the Supabase
CLI does; other files are named and not applied; `supabase/seed.sql` is data and is not applied) to an empty Postgres and
judges what the database looks like **at the end**, from the catalog. A later `REVOKE`, `DROP POLICY` or `ALTER ... SET`
counts; text scans cannot see them.

- **Where it runs.** A pinned Postgres 15.20.0 build (`checks/tools.tsv`, `postgres` rows; theseus-rs/postgresql-binaries,
  built in GitHub Actions from the git.postgresql.org source tag; the platform pins the hash it computed, and the
  release's own `.sha256` matched) is unpacked by `fetch-tool.sh`, initialised in a fresh temp directory and started as
  the job user with no TCP socket, only a unix socket. No Docker, no sudo, no network after the tool fetch. Live is
  Postgres 15.8; the minor gap does not matter for catalog rules. It starts under the `ci-plain` limits with
  `dynamic_shared_memory_type=mmap` (no `/dev/shm` use) and `max_connections=20`.
- **What it assumes Supabase provides.** `checks/access-standin.sql` (every statement says which Supabase file it copies):
  the roles `anon`, `authenticated`, `service_role`, `authenticator`, `postgres` (the migration role: not a superuser, as
  on Supabase, **and not CREATEROLE, unlike Supabase**: see "What runs from the repo"), `supabase_auth_admin`,
  `supabase_storage_admin` (also without CREATEROLE); the `auth` schema (`users` with `id`, `email`,
  `raw_user_meta_data`; `uid()`, `role()`, `email()`, `jwt()`); the `storage` schema (`buckets`, `objects` with RLS on and
  the grants Supabase gives, `foldername()`, `filename()`, `extension()`); the `extensions` schema with `pgcrypto`; and
  the default privileges **as read from the live Supabase database (`pg_default_acl`, read-only, 2026-12-19)**: for
  objects created by `postgres` in `public`, tables give `anon` SELECT and `authenticated` SELECT, INSERT, UPDATE, DELETE,
  sequences give `authenticated` SELECT and USAGE, and there are no function defaults (a new function keeps Postgres's own
  PUBLIC EXECUTE); in `storage`, for `supabase_storage_admin`, the four API roles get the table, sequence and function
  grants the stand-in lists. No other schema (guesthouse included) has default privileges. Not provided: pgvector, pg_cron, pg_net, vault. A migration that needs them
  fails at pass 1 with the real error (learning-indonesian is not in the first release for this reason). The contrib
  extensions that ship with the build are available (`btree_gist`, `unaccent`, `pgcrypto`, ...).
- **Rules.** In the exposed schemas (`storage` is added for 4 and 5):
  1. RLS is enabled on every table (FORCE RLS is not required), and on `storage.buckets` and `storage.objects`.
  2. Every RLS table has at least one policy.
  3. No grant to `anon` or PUBLIC on a table, view, sequence, column or function. PUBLIC `EXECUTE` counts (Postgres
     gives it by default; `REVOKE ... FROM PUBLIC` is the fix). Functions that `return trigger` are exempt.
  4. No policy that reaches PUBLIC or `anon` (no `TO`, `TO public`, `TO anon`), on the exposed schemas and on
     `storage`; no storage bucket with `public = true`.
  5. No policy `USING (true)` or `WITH CHECK (true)`, also not `TO authenticated`.
  6. Every `SECURITY DEFINER` function sets `search_path` (`''` or a list) and is not executable by PUBLIC or `anon`
     (a trigger function is exempt from the execute part). The functions the stand-in creates in `auth` and `storage`
     (`auth.uid()`, `storage.foldername()` and the others) must end as the stand-in made them: definition, owner,
     `SECURITY DEFINER` flag and settings are compared before and after the migrations (`pg_get_functiondef`); a change
     or a drop is a rule 6 finding, key `auth.uid()#stand-in`. New functions and triggers there stay allowed.
  7. Every view uses `security_invoker`.
  8. An INSERT, UPDATE or DELETE grant to `authenticated` on an RLS table needs a permissive policy for that command
     that reaches `authenticated`; otherwise the write is refused silently (the T24 lesson).
  9. Something was checked: at least one migration, at least one table in total across the listed schemas, every migration
     applies, and with `twice_from` the second apply (below). Rule 9 cannot be listed.
- **Apply twice.** With `twice_from`, every migration at or after that name is applied a second time on top of the end
  state: each must succeed, and `pg_dump --schema-only` of the exposed schemas plus `storage` must be identical before
  and after (the only thing normalised is the random token of pg_dump's `\restrict`/`\unrestrict` lines). Older files
  are not held to it; the run prints the cut and the counts.
- **Output.** Every rule prints what it looked at (counts per schema) and each finding as `schema.object#detail: rule N:
  text`; listed cases print as `known` with their reason. Exit 0 passed, 1 findings or a migration that does not apply,
  2 could not check.
- **What runs from the repo.** Only the migrations, as SQL, in the throwaway database. Three things keep a migration from
  reaching the job user's shell or files:
  1. The migration role is not a superuser **and not CREATEROLE** (nor are the two service owner roles it can `SET ROLE`
     to). This is the one deliberate difference from Supabase: on Postgres 15 a CREATEROLE role can grant itself
     `pg_execute_server_program` or `pg_read_server_files` and then `COPY ... PROGRAM` runs a command as the job user. Here
     `grant pg_execute_server_program to postgres` fails at pass 1 (tests, also through `SET ROLE`). A migration that
     creates or alters roles stops at pass 1 with the real error; neither repo's migrations do.
  2. **psql never parses a migration.** Each file is sent as one string with `psql -c`, prefixed with a comment line
     (a string that starts with a backslash is run by psql as a command). The server parses it, so a backslash command (at
     the start of a line, in the middle of one, or after a `'$$'` literal) is a syntax error and nothing runs. Limits: one
     argument is at most 128 KiB on Linux, so a larger file is a rule 9 line ("split the migration"; the largest file in
     either repo today is 34 KB); and each file runs as **one implicit transaction** (`CREATE INDEX CONCURRENTLY` and a
     file's own `BEGIN`/`COMMIT` behave accordingly).
  3. The rules' catalog queries run with `search_path=pg_catalog`, so a migration cannot create `public.unnest()` or
     `public.has_table_privilege()` and blind a rule.

  Each file has 300 s; a file that outlives it is a rule 9 line, not a crash, and the server backend running it is terminated (and waited for) before the next file runs. No repo script and no package install runs.
- **What it does not prove.** What a policy *expression* does (the attack tests do that); anything changed by hand in the
  live database; objects that exist only live; materialized views (rule 7 is about views only); defaults that live may have gained since the 2026-12-19 `pg_default_acl`
  read.

## Changing a pinned tool

`checks/update-tools.sh <name> <version>` fetches the upstream checksum files, rewrites the rows of that tool in
`checks/tools.tsv`, prints the old and new rows for review and runs the self-tests. It fails closed if a checksum is
missing. It handles gitleaks, node, bun, supabase, postgres and semgrep. For postgres (theseus-rs/postgresql-binaries) there is no combined checksum file: it fetches the `.sha256` that sits next to each of the two archives. Rows of other tools (semgrep and git included) stay byte-identical. For semgrep it reads PyPI's JSON, takes the
one `manylinux_*_x86_64` wheel (url on `files.pythonhosted.org`, `digests.sha256`) and regenerates the lock with `uv`;
it needs `uv`, and refuses unless the new lock pins that version and lists the wheel's sha256. The git row is edited by
hand.
