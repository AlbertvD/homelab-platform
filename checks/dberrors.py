#!/usr/bin/env python3
"""C6 database errors may not be ignored: turn the analyser's result (checks/dberrors.cjs) into the check's result.
Used by checks/dberrors.sh. Exit 0 passed, 1 violation, 2 could not check.

  dberrors.py <repo> <config-json> <policy-dir> <analysis.json>

What a site is, what counts as handled and the forms are described in the header of dberrors.cjs. This script does
the parts that are not about types: which files are in scope (directory globs from the policy, minus excludes with
reasons), whether every file in scope was in a TypeScript program, markers, old cases and the report.

Exit 2 ("could not check", never "0 drops") when: no @supabase types were found, a file in scope is in no program,
or 0 sites were found in the configured paths.

A marker 'db-error-ok: <reason>' allows every unhandled site of ONE statement: in a comment-only line directly above
the statement's first line, or in a // or /* */ comment trailing on that first line (as C2 and C7). A marker in a
string, or without a reason, does not allow it (without a reason it is a problem). Every marker found is listed in
the run output, and the run summary lists every added one.
Old cases: platform-old-cases/dberrors.txt from the policy dir, `file<TAB>count<TAB>reason<TAB>key`, key =
`<function>: <chain with table literal>: <form>` (whitespace collapsed), count per key. Reported at the line, never keyed on it.
"""
import json, os, re, subprocess, sys, collections

EXTS = (".ts", ".tsx", ".mts", ".cts")
MARKER_RE = re.compile(r"db-error-ok:(.*)", re.S)

LIMITS = ("limits: C6 proves that `error` is read where a database result is judged; it does not prove the user is told; "
          "a thrown error is only visible if the app has a global handler (an error boundary and an unhandledrejection handler). "
          "The branch of `if (error)` is handled when it throws, returns a value that contains error, calls something with error "
          "(or an expression reading it) as an argument, or calls a name in checks.dberrors.notifiers; nothing else is. So a logger.*(error) "
          "call that only logs is a false green, as is any call that receives error and ignores it, and a toast or setState without "
          "error that is not in notifiers is not handled. A read of error inside that branch counts only as a throw, a returned value or a call argument (const m = error, last = error do not). A read of error outside an `if (error)` branch (for example failed: !!error passed into state) counts as handled. "
          "Not detected: an error read only to skip a step (`if (!err) {...}` with no else), callers of a returned result, "
          "a handler outside checks.dberrors.handlers, untyped clients beyond the by-name fallback (a call named from or rpc that "
          "returns any is judged by name and counted), a result passed on in a way the check cannot follow (flagged as passed-unhandled), "
          "a builder stored and never awaited, JavaScript files, Deno edge functions with URL imports "
          "(untyped, outside node_modules), anything outside the configured paths (excluded paths are listed with their reasons; "
          "see checks/dberrors.cjs header). Promise.allSettled: every element is flagged `other` and only a marker allows it")


def marker_reason(comment):
    """-> None (no marker), "" (marker without a reason) or the reason."""
    m = MARKER_RE.search(comment)
    if not m: return None
    r = m.group(1).strip()
    return re.sub(r"\*/\s*\}?\s*$", "", r).strip()


def trailing_comment(line):
    """The // or /* comment that starts on this line outside a quote, or None."""
    q, i = None, 0
    while i < len(line):
        c = line[i]
        if q:
            if c == "\\": i += 2; continue
            if c == q: q = None
        elif c in "'\"`": q = c
        elif line.startswith(("//", "/*"), i): return line[i:]
        i += 1
    return None


def glob_rx(g):
    out, i = "", 0
    while i < len(g):
        if g.startswith("**/", i): out += "(?:.*/)?"; i += 3
        elif g.startswith("**", i): out += ".*"; i += 2
        elif g[i] == "*": out += "[^/]*"; i += 1
        elif g[i] == "?": out += "[^/]"; i += 1
        else: out += re.escape(g[i]); i += 1
    return re.compile("^" + out + "$", re.I)


def norm(s): return " ".join(s.split())


def load_old(policy):
    p = os.path.join(policy, "platform-old-cases", "dberrors.txt")
    entries, bad = {}, []
    if not os.path.isfile(p): return entries, bad
    for ln, raw in enumerate(open(p, encoding="utf-8").read().split("\n"), 1):
        if not raw.strip() or raw.lstrip().startswith("#"): continue
        parts = raw.split("\t")
        if len(parts) != 4 or not parts[1].strip().isdigit():
            print(f"COULD NOT CHECK: {p}:{ln}: want 'file<TAB>count<TAB>reason<TAB>text'", file=sys.stderr); sys.exit(2)
        f, cnt, reason, txt = parts[0], int(parts[1]), parts[2].strip(), norm(parts[3])
        if not reason: bad.append(f"{p}:{ln}: old case without a reason")
        entries[(f, txt)] = entries.get((f, txt), 0) + cnt
    return entries, bad


def read_markers(f, text):
    """-> (above, trail, listed, problems): above/trail = {line: reason}, listed = [(line, text)]."""
    above, trail, listed, problems = {}, {}, [], []
    for ln, l in enumerate(text.split("\n"), 1):
        if "db-error-ok:" not in l: continue
        s = l.strip()
        if s.startswith(("//", "/*", "*", "{/*")):
            r = marker_reason(s)
            if r is None: continue
            if r == "": problems.append(f"{f}:{ln}: 'db-error-ok:' marker without a reason")
            else: above[ln] = r; listed.append((ln, s))
        else:
            c = trailing_comment(l)
            r = marker_reason(c) if c else None
            if r == "": problems.append(f"{f}:{ln}: 'db-error-ok:' marker without a reason")
            elif r: trail[ln] = r; listed.append((ln, c.strip()))
    return above, trail, listed, problems


def main():
    repo, cfg, policy, analysis = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3], sys.argv[4]
    try: res = json.load(open(analysis, encoding="utf-8"))
    except (OSError, ValueError) as e:
        print(f"COULD NOT CHECK: the analyser wrote no usable result: {e}", file=sys.stderr); return 2
    print(LIMITS)
    if res.get("fatal"):
        print(f"COULD NOT CHECK: {res['fatal']}", file=sys.stderr); return 2
    print(f"typescript {res['tsVersion']} at {os.path.normpath(os.path.join(repo, cfg.get('root', '.'), 'node_modules/typescript'))} (from the repo's lockfile; install scripts are not run)")
    sb = res["sbPackages"]
    if not sb:
        print("COULD NOT CHECK: no @supabase types were found in any program (is @supabase/supabase-js installed, and does a configured project import it?); this is not '0 drops'", file=sys.stderr)
        print("  fix: check checks.dberrors.projects and the repo's dependencies", file=sys.stderr); return 2
    print("@supabase packages found: " + ", ".join(f"@supabase/{k} {v}" for k, v in sorted(sb.items())))
    print("projects built: " + ", ".join(f"{p['project']} ({p['files']} files)" for p in res["projects"]))

    inc = [glob_rx(g) for g in cfg["paths"]]
    exc = [(glob_rx(e["glob"]), e) for e in cfg.get("exclude", [])]
    for g in cfg["paths"]:
        if re.search(r"\*\.|\.(tsx|jsx|ts|js|mjs)$", g):
            print(f"COULD NOT CHECK: paths '{g}' names a file pattern; paths are directory globs, not file patterns", file=sys.stderr); return 2
    r = subprocess.run(["git", "-C", repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                       capture_output=True, env={"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", "/tmp")})
    if r.returncode: print("COULD NOT CHECK: git ls-files failed", file=sys.stderr); return 2
    allf = [f for f in r.stdout.decode("utf-8", "replace").split("\0") if f]
    isf = lambda f: os.path.isfile(os.path.join(repo, f))
    matched = sorted(f for f in allf if any(x.match(f) for x in inc) and isf(f) and f.lower().endswith(EXTS) and not f.lower().endswith(".d.ts"))
    scope = [f for f in matched if not any(x.match(f) for x, _ in exc)]
    print(f"scope: paths={cfg['paths']} exclude={[e['glob'] for e in cfg.get('exclude', [])]} files matched={len(matched)} in scope={len(scope)}")
    for e in cfg.get("exclude", []): print(f"  excluded: {e['glob']} ({e['reason']})")
    for n in cfg.get("notifiers", []): print(f"  notifier: {n['name']} ({n['reason']})")
    if not scope:
        print("COULD NOT CHECK: no TypeScript file is left under the configured paths (0 files in scope)", file=sys.stderr)
        print("  fix: set checks.dberrors.paths to what this repo has (directory globs such as src/**)", file=sys.stderr); return 2
    real_repo = os.path.realpath(repo)
    for f in scope:
        full = os.path.join(repo, f)
        if os.path.islink(full):
            t = os.path.realpath(full)
            if not (t == real_repo or t.startswith(real_repo + os.sep)) or not os.path.isfile(t):
                print(f"COULD NOT CHECK: {f} is a symlink pointing outside the repo or to something that is not a file", file=sys.stderr); return 2
    analysed = set(res["files"])
    uncovered = [f for f in scope if f not in analysed]
    if uncovered:
        print(f"COULD NOT CHECK: {len(uncovered)} file(s) in the configured paths are in no program of checks.dberrors.projects (they would be judged by nobody):", file=sys.stderr)
        for f in uncovered[:20]: print("  " + f, file=sys.stderr)
        print("  fix: list the project that includes them in checks.dberrors.projects, or exclude them with a reason", file=sys.stderr); return 2
    sites = [s for s in res["sites"] if s["file"] in set(scope)]
    if not sites:
        print("COULD NOT CHECK: 0 sites found in the configured paths: no database call was judged; this is not '0 drops'", file=sys.stderr)
        print("  fix: check checks.dberrors.paths and projects (a solution tsconfig is followed through its references)", file=sys.stderr); return 2
    n_name = sum(1 for s in sites if s["byName"])
    print(f"sites: {len(sites)} judged ({len(sites) - n_name} by type, {n_name} sites judged by name: untyped client, call named from or rpc returning any)")

    old, bad_old = load_old(policy)
    problems = list(bad_old)
    markers, hits, allowed = {}, collections.OrderedDict(), 0
    listed_markers = []
    for f in scope:
        try: text = open(os.path.join(repo, f), encoding="utf-8", errors="replace").read()
        except OSError as e: print(f"COULD NOT CHECK: cannot read {f}: {e}", file=sys.stderr); return 2
        a, t, lst, pr = read_markers(f, text)
        markers[f] = (a, t); problems += pr; listed_markers += [(f, ln, s) for ln, s in lst]
    for s in sorted(sites, key=lambda s: (s["file"], s["line"])):
        if s["handled"]: continue
        a, t = markers[s["file"]]
        if s["stmtLine"] - 1 in a or s["stmtLine"] in t: allowed += 1; continue
        key = norm(f"{s['fn']}: {s['chain']}: {s['form']}")
        hits.setdefault((s["file"], key), []).append(s)
    n_unhandled = sum(len(v) for v in hits.values()) + allowed
    forms = collections.Counter(s["form"] for v in hits.values() for s in v)
    cats = collections.Counter(s["cat"] for s in sites)
    print(f"by package: {dict(cats)}; handled: {sum(1 for s in sites if s['handled'])}; not handled: {n_unhandled}; allowed by marker: {allowed}; new or old: {sum(len(v) for v in hits.values())}")
    for f, ln, s in listed_markers: print(f"marker: {f}:{ln}: {s[:160]}")
    for (f, key), occ in hits.items():
        listed = old.get((f, key), 0)
        if len(occ) > listed:
            s = occ[0]; extra = len(occ) - listed
            also = f"  (also at line {', '.join(str(o['line']) for o in occ[1:6])})" if len(occ) > 1 else ""
            problems.append(f"{f}:{s['line']}: [{s['form']}] {key}" + (f"  ({extra} more than the {listed} listed)" if listed else "") + also
                            + f"\n      key (copy into platform-old-cases/dberrors.txt): {key}")
    for (f, key), n in old.items():
        have = len(hits.get((f, key), []))
        if have < n: print(f"note: old case listed {n}, present {have}: shrink or remove it in platform-old-cases/dberrors.txt: {f}: {key[:100]}")
    if problems:
        print(f"FAIL: {len(problems)} database result(s) whose error is not handled:", file=sys.stderr)
        for p in problems[:60]: print("  " + p, file=sys.stderr)
        print("  fix: read `error` and throw or show it (if (error) throw error), or add .throwOnError(); or for a reviewed case add 'db-error-ok: <reason>' "
              "in a comment-only line directly above the statement's first line or trailing on it; or list an existing one in platform-old-cases/dberrors.txt", file=sys.stderr)
        return 1
    print(f"PASS: every database result in {len(scope)} files has its error handled, sites: {len(sites)} ({sum(old.values()) if old else 0} old cases listed, {allowed} allowed by marker)")
    return 0


sys.exit(main())
