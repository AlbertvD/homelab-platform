# Lean

This file is a platform rule file. In a consuming repo it is a copy: do not edit it there (when `checks.rules` is enforce, C8 fails on any change). A rule in `.claude/rules/*.md` outside `platform/` that names a rule of this file replaces that rule for this repo.

It applies to every design, build and review. The gate judges none of the rules below.

## Lessons first
- Before designing, building or reviewing, search OpenBrain for lessons at least twice: once filtered by stack, once in plain words. Not enforced.
- Report the lesson ids and what each changed, or "none found" with the searches used. If the session has no OpenBrain tool, say so. Not enforced.

## Before writing code
- Stop at the first answer that holds: it does not need to exist; this repo already does it (name the file); the platform or an installed package does it; otherwise write the minimum that works. Not enforced.
- Omission test: say what breaks if a part is left out. A part that only solves a problem another part of the same design creates goes, together with what created it. Not enforced.
- Copying is not reuse: move shared code to one place, or say in one line why not. Not enforced.
- Before reusing code, check that your caller meets the same conditions as its current callers. Not enforced.
- Judge against the real load, and name the load you assumed. Not enforced.

## Never cut
- Input checks at boundaries, data safety, security, accessibility, and anything that was asked for. Not enforced as a whole (`stack.md` lists what the gate refuses).
- Each edge case the brief names has a test. Not enforced.
- A deliberate shortcut carries a comment with its limit and when to revisit it. Not enforced.
