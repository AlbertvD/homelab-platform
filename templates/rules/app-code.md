---
paths:
  - "src/**/*.{ts,tsx}"
---
# App code

This file is a copy of the platform's rule file: do not edit it here (when `checks.rules` is enforce, C8 fails on any change). A rule in `.claude/rules/*.md` outside `platform/` that names a rule of this file replaces that rule for this repo.

- Every database error is handled. Enforced by C6 inside `checks.dberrors.paths`, minus its `exclude` entries, old cases and lines marked `db-error-ok: <reason>`. C6 limit in one line: it proves `error` is read where a result is judged, not that anything is shown, so a call that receives `error` and ignores it, or a log line, is a false green.
- Every database error is shown to the user. Not enforced.
- A write that RLS refuses returns 0 rows and no error (OpenBrain lesson 9a3e1b4d). Select the rows back, or use a database function that raises. Not enforced.
- A write in several steps goes in one database function, not in several client calls. Not enforced.
- A route-level error boundary (one per route counts) plus global `unhandledrejection` and `error` handlers. Not enforced. This is why C6 accepts a throw: a thrown error is only visible if these exist.
- The repo's own ADRs, architecture and design pages come first and win over the four lines here. Read them before adding a page or module. Not enforced.
- Pages draw, modules know: queries and rules sit in a module, not in a page. Not enforced.
- A module hides much behind a small front door. One that only passes on goes. Not enforced.
- The repo's AGENTS.md says in one line how many people the app is for. Build for that number, not for more. Not enforced.
