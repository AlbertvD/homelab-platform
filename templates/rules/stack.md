# Stack

This file is a copy of the platform's rule file: do not edit it here (when `checks.rules` is enforce, C8 fails on any change). A rule in `.claude/rules/*.md` outside `platform/` that names a rule of this file replaces that rule for this repo.

Each rule line below says "enforced by C<n> (scope)" or "not enforced". Where it says "not enforced", nothing in the gate catches a break.

## Default stack (not enforced: the gate reads no library version)
- React 19, React Router 8, Tailwind 4, Supabase, shadcn/ui.
- Docker for homelab apps, Cloudflare for public ones.
- Exception, named here and not inferred: learning-indonesian stays on Mantine, not shadcn/ui.
- `checks/tools.tsv` in the platform, at the commit this repo pins, holds tool versions (gitleaks, node, bun, semgrep, git). It does not hold library versions (React, React Router, Tailwind, Supabase); those are not enforced.

## What the gate refuses (limits of each: `docs/gate.md` in the platform, at the pinned commit)
- C1 secrets: gitleaks over the full history.
- C2 destructive operations: `DROP TABLE`, `rm -rf /` and the like, in configured paths.
- C5 typecheck, tests, build: the configured commands; tests only as `testing.md` says.
- C3 database access: the migrations are applied to a throwaway Postgres and the end state is judged: RLS on every table, a policy per RLS table, no grant or policy open to `anon` or PUBLIC, no public storage bucket, no `(true)` policy, `SECURITY DEFINER` functions with `search_path`, views with `security_invoker`, and no write grant without a policy. Known cases are listed with a reason in `checks.access.known`.
- C6 database errors: a Supabase result whose `error` is not handled, in configured paths.
- C7 controls: hand-built controls, in configured paths. See `ui.md`.
- C8 rules: when `checks.rules` is enforce, these files must equal the platform's copy at the pinned commit. C8 proves the files are present and not excluded at the project layer; user, local and managed settings, and a repo rule that overrides, are not visible. Fix: run `checks/install-rules.sh <repo-dir>` from the platform at that commit and commit `.claude/rules/platform/`.
