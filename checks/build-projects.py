#!/usr/bin/env python3
"""List TypeScript projects for C5: every tsconfig*.json outside node_modules must be named in
config 'projects' or 'not_projects' (with reason). Prints '<tsc-b|tsc-p> <path>' per project.
Exit 0, or 2 when a tsconfig is unlisted / a listed path does not exist."""
import json, os, re, sys

def jsonc(s):
    out, i, n, q = [], 0, len(s), False
    while i < n:
        c = s[i]
        if q:
            out.append(c)
            if c == "\\": out.append(s[i + 1]); i += 1
            elif c == '"': q = False
        elif c == '"': q = True; out.append(c)
        elif s.startswith("//", i):
            while i < n and s[i] != "\n": i += 1
            continue
        elif s.startswith("/*", i):
            i = s.find("*/", i) + 2 or n; continue
        else: out.append(c)
        i += 1
    return json.loads(re.sub(r",(\s*[}\]])", r"\1", "".join(out)))

repo, cfg = sys.argv[1], json.loads(sys.argv[2])
found = []
for d, dirs, files in os.walk(repo):
    dirs[:] = [x for x in dirs if x not in ("node_modules", ".git")]
    for f in files:
        if re.fullmatch(r"tsconfig.*\.json", f): found.append(os.path.relpath(os.path.join(d, f), repo))
found.sort()
projects, skip = set(cfg["projects"]), {e["path"] for e in cfg["not_projects"]}
bad = [f for f in found if f not in projects and f not in skip]
missing = [p for p in sorted(projects | skip) if not os.path.isfile(os.path.join(repo, p))]
if bad or missing:
    for f in bad: print(f"COULD NOT CHECK: tsconfig not named in checks.build.projects or not_projects: {f}", file=sys.stderr)
    for f in missing: print(f"COULD NOT CHECK: listed project does not exist: {f}", file=sys.stderr)
    print("  fix: list every tsconfig*.json in 'projects', or in 'not_projects' with a reason", file=sys.stderr)
    sys.exit(2)
for p in sorted(projects):
    try: refs = bool(jsonc(open(os.path.join(repo, p), encoding="utf-8").read()).get("references"))
    except ValueError as e: print(f"COULD NOT CHECK: {p} is not parseable: {e}", file=sys.stderr); sys.exit(2)
    print(("tsc-b " if refs else "tsc-p ") + p)
print(f"# tsconfig files found: {len(found)}, typechecked: {len(projects)}, skipped with reason: {len(skip)}", file=sys.stderr)
