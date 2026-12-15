#!/usr/bin/env python3
"""C2 destructive operations: scan the CURRENT content of files matching the configured paths.
Used by checks/destructive.sh. Exit 0 passed, 1 violation, 2 could not check.

.sql files: split into statements on ';' outside comments, quoted strings and dollar-quoted
bodies. Comments never match; text inside strings DOES match. A dollar-quoted body is scanned
as its own statements. Other files: line by line, lines starting with '#' never match.
A marker 'destructive-ok: <reason>' in a comment on the statement's first line, or on a
comment-only line directly above, allows it. Old cases: platform-old-cases/destructive.txt.
"""
import json, os, re, subprocess, sys, collections

PATTERNS = [
    ("rm-rf-root", r"(?:^|[^a-z])rm\s+(?:-[a-z]+\s+)+/\*?(?:[\s\"';&|)]|$)"),
    ("drop-table", r"\bDROP\s+TABLE\b"),
    ("drop-database", r"\bDROP\s+DATABASE\b"),
    ("drop-column", r"\bDROP\s+COLUMN\b"),
    ("drop-schema", r"\bDROP\s+SCHEMA\b"),
    ("truncate-table", r"\bTRUNCATE\s+TABLE\b"),
    ("truncate-bare", r"^\s*[\"']?TRUNCATE\s+[\"a-z]"),
    ("docker-prune-all", r"docker\s+system\s+prune\s+(?:-[a-z]+\s+)*-[a-z]*a"),
    ("docker-volume-rm", r"docker\s+volume\s+rm\b"),
    ("docker-volume-prune", r"docker\s+volume\s+prune\b"),
    ("force-push-main-a", r"git\s+push\b.*[\s:](?:main|master)(?:\s.*)?\s--force"),
    ("force-push-main-b", r"git\s+push\b.*\s(?:--force[a-z-]*|-f)\s.*(?:main|master)(?:[^a-z0-9_-]|$)"),
    ("mkfs", r"mkfs\."),
    ("dd-to-device", r"dd\s+if=.*of=/dev"),
]
PATTERNS = [(n, re.compile(p, re.I | re.S)) for n, p in PATTERNS]
DELETE_RE = re.compile(r"\bDELETE\s+FROM\b", re.I)
WHERE_RE = re.compile(r"\bWHERE\b", re.I)
MARKER_RE = re.compile(r"destructive-ok:([ \t]*)(\S?)")
TAG_RE = re.compile(r"\$(?:[A-Za-z_\x80-\U0010ffff][A-Za-z0-9_\x80-\U0010ffff]*)?\$")


class Unclosed(Exception):
    pass


def hits_in(text):
    found = [n for n, rx in PATTERNS if rx.search(text)]
    if DELETE_RE.search(text) and not WHERE_RE.search(text):
        found.append("delete-without-where")
    return found


def split_sql(text, base_line, stmts, comments):
    """Append (first_line, text) to stmts, (line, text, comment_only) to comments."""
    i, n, line = 0, len(text), base_line
    cur, start, code_on_line = [], None, False

    def emit():
        nonlocal cur, start
        s = "".join(cur)
        if s.strip():
            stmts.append((start, s))
        cur, start = [], None

    def put(s, ln):
        nonlocal start
        if start is None and s.strip():
            start = ln
        cur.append(s)

    while i < n:
        c = text[i]
        if c == "\n":
            line += 1; code_on_line = False; cur.append(" "); i += 1
        elif c.isspace():
            cur.append(" "); i += 1
        elif text.startswith("--", i):
            j = text.find("\n", i); j = n if j < 0 else j
            comments.append((line, text[i:j], not code_on_line)); cur.append(" "); i = j
        elif text.startswith("/*", i):
            depth, j, ln0, only = 1, i + 2, line, not code_on_line
            buf = ""
            while j < n and depth:
                if text.startswith("/*", j): depth += 1; buf += "/*"; j += 2
                elif text.startswith("*/", j): depth -= 1; j += 2; buf += "*/" if depth else ""
                else:
                    buf += text[j]; j += 1
            if depth: raise Unclosed(f"unclosed block comment starting on line {ln0}")
            for k, part in enumerate(buf.split("\n")):
                comments.append((ln0 + k, part, only if k == 0 else True))
            line = ln0 + buf.count("\n"); cur.append(" "); i = j
            code_on_line = code_on_line or False
        elif c in "'\"":
            ln0 = line
            esc = c == "'" and i > 0 and text[i - 1] in "eE" and (i < 2 or not re.match(r"[A-Za-z0-9_$]", text[i - 2]))
            j = i + 1
            while True:
                if j >= n: raise Unclosed(f"unclosed quote starting on line {ln0}")
                if esc and text[j] == "\\": j += 2; continue
                if text[j] == c:
                    if j + 1 < n and text[j + 1] == c: j += 2; continue
                    break
                j += 1
            seg = text[i:j + 1]
            put(seg.replace("\n", " "), ln0); line += seg.count("\n"); code_on_line = True; i = j + 1
        elif c == "$" and (i == 0 or not re.match(r"[A-Za-z0-9_$]", text[i - 1])) and TAG_RE.match(text, i):
            tag = TAG_RE.match(text, i).group(0)
            j = text.find(tag, i + len(tag))
            if j < 0: raise Unclosed(f"unclosed dollar quote {tag} on line {line}")
            body = text[i + len(tag):j]
            ln_body = line + text.count("\n", i, i + len(tag))
            put(tag + " " + tag, line)
            split_sql(body, ln_body, stmts, comments)
            line += text.count("\n", i, j + len(tag)); code_on_line = True; i = j + len(tag)
        elif c == ";":
            emit(); i += 1; code_on_line = True
        else:
            put(c, line); code_on_line = True; i += 1
    emit()


def glob_rx(g):
    out, i = "", 0
    while i < len(g):
        if g.startswith("**/", i): out += "(?:.*/)?"; i += 3
        elif g.startswith("**", i): out += ".*"; i += 2
        elif g[i] == "*": out += "[^/]*"; i += 1
        elif g[i] == "?": out += "[^/]"; i += 1
        else: out += re.escape(g[i]); i += 1
    return re.compile("^" + out + "$")


def norm(s): return " ".join(s.split())


def load_old(repo):
    p = os.path.join(repo, "platform-old-cases", "destructive.txt")
    entries, bad = {}, []
    if not os.path.isfile(p): return entries, bad, None
    for ln, raw in enumerate(open(p, encoding="utf-8").read().split("\n"), 1):
        if not raw.strip() or raw.lstrip().startswith("#"): continue
        parts = raw.split("\t")
        if len(parts) != 4 or not parts[1].strip().isdigit():
            print(f"COULD NOT CHECK: {p}:{ln}: want 'file<TAB>count<TAB>reason<TAB>text'", file=sys.stderr); sys.exit(2)
        f, cnt, reason, txt = parts[0], int(parts[1]), parts[2].strip(), norm(parts[3])
        if not reason: bad.append(f"{p}:{ln}: old case without a reason")
        entries[(f, txt)] = entries.get((f, txt), 0) + cnt
    return entries, bad, p


def main():
    repo, cfg = sys.argv[1], json.loads(sys.argv[2])
    inc = [glob_rx(g) for g in cfg["paths"]]
    exc = [glob_rx(e["glob"]) for e in cfg["exclude"]]
    r = subprocess.run(["git", "-C", repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                       capture_output=True, env={"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", "/tmp")})
    if r.returncode: print("COULD NOT CHECK: git ls-files failed", file=sys.stderr); return 2
    files = sorted(f for f in r.stdout.decode("utf-8", "replace").split("\0") if f
                   and any(x.match(f) for x in inc) and not any(x.match(f) for x in exc)
                   and os.path.isfile(os.path.join(repo, f)) and not os.path.islink(os.path.join(repo, f)))
    print(f"scope: paths={cfg['paths']} exclude={[e['glob'] for e in cfg['exclude']]} files matched={len(files)}")
    if not files:
        print("COULD NOT CHECK: no file matches the configured paths (0 files scanned)", file=sys.stderr)
        print("  fix: set checks.destructive.paths to what this repo has, or mode off with a reason", file=sys.stderr); return 2
    old, bad_old, _ = load_old(repo)
    problems, hits, allowed, units = list(bad_old), collections.OrderedDict(), 0, 0
    for f in files:
        try: text = open(os.path.join(repo, f), encoding="utf-8", errors="replace").read()
        except OSError as e: print(f"COULD NOT CHECK: cannot read {f}: {e}", file=sys.stderr); return 2
        markers = {}   # line -> list of (has_reason, comment_only)
        items = []     # (first_line, text)
        if f.lower().endswith(".sql"):
            comments = []
            try: split_sql(text, 1, items, comments)
            except Unclosed as e: print(f"COULD NOT CHECK: {f}: {e}", file=sys.stderr); return 2
            for ln, ctext, only in comments:
                for m in MARKER_RE.finditer(ctext): markers.setdefault(ln, []).append((bool(m.group(2)), only))
        else:
            for ln, l in enumerate(text.split("\n"), 1):
                for m in MARKER_RE.finditer(l):
                    only = l.lstrip().startswith(("#", "//", "--"))
                    markers.setdefault(ln, []).append((bool(m.group(2)), only))
                if not l.lstrip().startswith("#"): items.append((ln, l))
        for ln, ms in markers.items():
            if any(not ok for ok, _ in ms): problems.append(f"{f}:{ln}: 'destructive-ok:' marker without a reason")
        for ln, s in items:
            units += 1
            found = hits_in(s)
            if not found: continue
            ok_here = any(ok for ok, _ in markers.get(ln, []))
            ok_above = any(ok and only for ok, only in markers.get(ln - 1, []))
            if ok_here or ok_above: allowed += 1; continue
            hits.setdefault((f, norm(s)), []).append((ln, found))
    by_pat = collections.Counter(p for v in hits.values() for _, ps in v for p in ps)
    gone = [k for k in old if k not in hits]
    for (f, txt), occ in hits.items():
        listed = old.get((f, txt), 0)
        if len(occ) > listed:
            ln, ps = occ[0]
            extra = len(occ) - listed
            problems.append(f"{f}:{ln}: [{', '.join(ps)}] {txt[:140]}" + (f"  ({extra} more than the {listed} listed)" if listed else ""))
    print(f"scanned {units} statements/lines in {len(files)} files; hits={sum(len(v) for v in hits.values())} "
          f"allowed by marker={allowed}; by pattern={dict(by_pat)}")
    for f, txt in gone: print(f"note: old case no longer present, remove it from the list: {f}: {txt[:100]}")
    if problems:
        print(f"FAIL: {len(problems)} destructive operation(s) not allowed:", file=sys.stderr)
        for p in problems[:50]: print("  " + p, file=sys.stderr)
        print("  fix: remove it; or for a reviewed case add 'destructive-ok: <reason>' in a comment on its first line"
              " (or the comment-only line above); or list an existing one in platform-old-cases/destructive.txt", file=sys.stderr)
        return 1
    print(f"PASS: no new destructive operations in {len(files)} files ({sum(old.values()) if old else 0} old cases listed)")
    return 0


sys.exit(main())
