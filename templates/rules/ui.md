---
paths:
  - "src/**/*.tsx"
---
# UI

This file is a copy of the platform's rule file: do not edit it here (when `checks.rules` is enforce, C8 fails on any change). A rule in `.claude/rules/*.md` outside `platform/` that names a rule of this file replaces that rule for this repo.

- Controls (buttons, inputs, selects, textareas, clickable elements) come from the component library, not from hand-built tags. Enforced by C7 only inside `checks.controls.paths` of `platform.config.json`, minus its `exclude` entries, old cases and lines marked `controls-ok: <reason>`. C7 limits in one line: it does not see `<Card onClick>`, `<motion.button>`, a `{...props}` handler, a role set through a variable, and a regex literal or a quote the reader cannot follow can hide a handler; a `<button>` in a comment counts as a hit.
- The library folder (`components/ui`) is the only place for hand-built controls. Which folder that is, is this repo's policy (`checks.controls.exclude`), not something C7 knows: enforced by C7 only as that config says.
- Tokens (colours, spacing, radii, fonts) are set once, in one place, and used by name. Not enforced.
- Keyboard focus is visible on every control. Not enforced.
- Every view that loads data handles four states: loading, empty, filled and failed. Never a blank page. Not enforced.
- A failed action tells the user so, in the app's own words. Not enforced.
- A button that sends something is off while it runs, so tapping twice does not send twice. Not enforced.
