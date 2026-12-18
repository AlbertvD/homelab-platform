#!/usr/bin/env python3
"""List TypeScript projects for C5: every tsconfig*.json outside node_modules must be named in
config 'projects' or 'not_projects' (with reason). Prints '<tsc-b|tsc-p> <path>' per project.
Exit 0, or 2 when a tsconfig is unlisted / a listed path does not exist.
With --reachable (C6): print every project reachable from config 'projects' through 'references', one repo-relative
path per line, using the same resolution as C5 (reachable_projects). Nothing else is checked."""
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
            j = s.find("*/", i + 2)
            if j < 0: raise ValueError("unclosed /* comment")
            i = j + 2; continue
        else: out.append(c)
        i += 1
    return json.loads(re.sub(r",(\s*[}\]])", r"\1", "".join(out)))

repo, cfg = sys.argv[1], json.loads(sys.argv[2])
NOCHECK = "--nocheck" in sys.argv[3:]

def show_config(node, tsc, path):
    """Effective config as TypeScript itself resolves it (extends through relative paths, node_modules and
    package 'exports', all of it). Exit 2 if tsc cannot produce it."""
    import subprocess
    r = subprocess.run([node, tsc, "-p", path, "--showConfig"], cwd=repo, capture_output=True, text=True, stdin=subprocess.DEVNULL,
                       env={"PATH": "/usr/bin:/bin", "LANG": "C"})
    try:
        if r.returncode: raise ValueError((r.stdout + r.stderr).strip()[:300])
        return json.loads(r.stdout)
    except ValueError as e:
        print(f"COULD NOT CHECK: tsc --showConfig failed for {os.path.relpath(path, repo)}: {e}", file=sys.stderr); sys.exit(2)

def reachable_projects(start):
    """The listed project and every project it references (showConfig does not follow references)."""
    seen, todo = [], [start]
    while todo:
        p = todo.pop()
        if p in seen: continue
        seen.append(p)
        try: c = jsonc(open(p, encoding="utf-8").read())
        except (ValueError, OSError) as e:
            print(f"COULD NOT CHECK: {os.path.relpath(p, repo)} is not parseable: {e}", file=sys.stderr); sys.exit(2)
        for ref in c.get("references", []) or []:
            rp = os.path.normpath(os.path.join(os.path.dirname(p), ref.get("path", "") if isinstance(ref, dict) else ""))
            if os.path.isdir(rp): rp = os.path.join(rp, "tsconfig.json")
            if os.path.isfile(rp): todo.append(rp)
    return seen

if "--reachable" in sys.argv[3:]:
    out = []
    for p in cfg["projects"]:
        full = os.path.join(repo, p)
        if not os.path.isfile(full):
            print(f"COULD NOT CHECK: listed project does not exist: {p}", file=sys.stderr); sys.exit(2)
        for q in reachable_projects(full):
            r = os.path.relpath(q, repo)
            if r.startswith(".."):
                print(f"COULD NOT CHECK: project {r} is outside the repo", file=sys.stderr); sys.exit(2)
            if r not in out: out.append(r)
    print("\n".join(out)); sys.exit(0)
if NOCHECK:
    node, tsc = sys.argv[sys.argv.index("--node") + 1], sys.argv[sys.argv.index("--tsc") + 1]
    bad = []
    for p in sorted(set(cfg["projects"])):
        for q in reachable_projects(os.path.join(repo, p)):
            if (show_config(node, tsc, q).get("compilerOptions") or {}).get("noCheck") is True: bad.append(q)
    if bad:
        for b in sorted(set(bad)): print(f"FAIL: noCheck: true in the effective config of {os.path.relpath(b, repo)} (a listed project or one it references; read with tsc --showConfig, so extends of any kind count): typechecking is switched off", file=sys.stderr)
        print("  fix: remove noCheck from that config", file=sys.stderr); sys.exit(1)
    print("noCheck: none in the effective config (tsc --showConfig) of listed projects and their references"); sys.exit(0)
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
