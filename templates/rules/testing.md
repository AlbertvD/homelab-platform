---
paths:
  - "**/*.{test,spec}.{ts,tsx}"
  - "**/__tests__/**"
  - "tests/**"
  - "e2e/**"
  - "src/test/**"
---
# Testing

This file is a copy of the platform's rule file: do not edit it here (when `checks.rules` is enforce, C8 fails on any change). A rule in `.claude/rules/*.md` outside `platform/` that names a rule of this file replaces that rule for this repo.

- Every test asserts something. A test without an `expect()` call is red; `expect(x)` with no matcher counts as an assertion. Enforced by C5 only when `checks.build.tests.runner` is `vitest`, and only for vitest tests: Playwright tests (`e2e/`) are not covered, and in a `test.concurrent` test the global `expect` can borrow another test's count.
- One page test per route in the router. Not enforced.
- Each test goes red when the code it guards is removed. Not enforced.
