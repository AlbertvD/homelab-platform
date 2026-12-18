#!/usr/bin/env python3
"""C2 destructive operations: scan the CURRENT content of files matching the configured paths.
Used by checks/destructive.sh. Exit 0 passed, 1 violation, 2 could not check.

.sql files: split into statements on ';' outside comments, quoted strings and dollar-quoted
bodies. Comments never match; text inside strings DOES match. A dollar-quoted body is scanned
as its own statements. Other files: line by line, lines starting with '#' never match.

Limits (not detected, by design of a text scan; the same list is printed on every run):
  - a '#' inside a quoted string counts as the start of a comment when looking for markers
  - a double-quoted identifier named like a keyword (delete from t as "where") is not interpreted
  - ALTER TABLE on a quoted name containing a space is not matched by the column-drop pattern
  - 'rm -rf -- /' (a bare -- before the path) is not matched
  - SQL built by concatenation ('dr' || 'op table'), operations hidden behind another tool or a variable,
    a statement whose WHERE or marker sits in a place this scan does not look at, and anything outside
    the configured paths are not detected either. Shell files are
checked per logical line (backslash continuations joined), so SQL spread over several lines
inside a shell script can give false positives (use a marker or an old case).

A marker 'destructive-ok: <reason>' in a comment on the statement's first line, or on a
comment-only line directly above, allows it. Old cases: platform-old-cases/destructive.txt.
"""
import json, os, re, subprocess, sys, collections

PATTERNS = [
    ("rm-rf-root", r"(?:^|[^a-z])rm\s+(?:(?:-[a-z]+|--[a-z-]+)\s+)+/\*?(?:[\s\"';&|)]|$)"),
    ("drop-table", r"\bDROP\s+TABLE\b"),
    ("drop-database", r"\bDROP\s+DATABASE\b"),
    ("drop-column", r"\bDROP\s+COLUMN\b"),
    ("drop-schema", r"\bDROP\s+SCHEMA\b"),
    # ALTER TABLE t DROP c / DROP IF EXISTS c (COLUMN is optional in Postgres); not DROP CONSTRAINT/DEFAULT/NOT NULL
    ("drop-column", r"\bALTER\s+TABLE\s+(?:IF\s+EXISTS\s+)?(?:ONLY\s+)?[\w.\"]+\s*\*?\s*(?:[^;]*,\s*)?DROP\s+(?!CONSTRAINT\b|COLUMN\b|DEFAULT\b|NOT\b|EXPRESSION\b|IDENTITY\b)(?:IF\s+EXISTS\s+)?[\w\"]"),
    ("truncate-table", r"\bTRUNCATE\s+TABLE\b"),
    ("truncate-bare", r"(?<![\w.])TRUNCATE\s+(?!ON\b|OR\b|TABLE\b)[\"a-z_]"),
    ("docker-prune-all", r"docker\s+system\s+prune\s+(?:-[a-z]+\s+)*-[a-z]*a"),
    ("docker-volume-rm", r"docker\s+volume\s+rm\b"),
    ("docker-volume-prune", r"docker\s+volume\s+prune\b"),
    ("podman-prune-all", r"podman\s+system\s+prune\s+(?:-[a-z]+\s+)*-[a-z]*a"),
    ("podman-system-reset", r"podman\s+system\s+reset\b"),
    ("podman-volume-rm", r"podman\s+volume\s+rm\b"),
    ("podman-volume-prune", r"podman\s+volume\s+prune\b"),
    # compose down with -v / --volumes anywhere after 'down' on the same command: removes named volumes
    ("docker-compose-down-v", r"docker(?:\s+|-)compose\s+(?:[^\n;&|]*\s)?down\s+(?:[^\n;&|]*\s)?(?:-[a-z]*v[a-z]*|--volumes)(?=[\s;&|)\"']|$)"),
    ("podman-compose-down-v", r"podman(?:\s+|-)compose\s+(?:[^\n;&|]*\s)?down\s+(?:[^\n;&|]*\s)?(?:-[a-z]*v[a-z]*|--volumes)(?=[\s;&|)\"']|$)"),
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


LIMITS = ("limits: not detected: SQL built by concatenation, operations behind other tools; "
          "a # inside a quoted string counts as a comment for markers; double-quoted identifiers named like "
          "keywords (as \"where\") are not interpreted; ALTER TABLE on a quoted name with a space is not matched; "
          "'rm -rf -- /' (with a bare --) is not matched (see checks/destructive.py header)")


class Unclosed(Exception):
    pass


def own_part(tail):
    """Depth-0, outside-string text of a DELETE's own clause: stops at the ')' that closes the group the
    DELETE sits in (CTE, subquery), at a ';' and at RETURNING; parenthesised and quoted text is skipped."""
    out, depth, i, n = [], 0, 0, len(tail)
    while i < n:
        c = tail[i]
        if c == "'":
            j = i + 1
            while j < n:
                if tail[j] == "'":
                    if j + 1 < n and tail[j + 1] == "'": j += 2; continue
                    break
                j += 1
            if j >= n: break   # stray quote (e.g. the end of an EXECUTE string): nothing after it is trusted
            i = j + 1; continue
        if c == "(": depth += 1
        elif c == ")":
            if depth == 0: break          # the group holding the DELETE ends here
            depth -= 1
        elif c == ";" and depth == 0: break
        elif depth == 0: out.append(c)
        i += 1
    txt = "".join(out)
    m = re.search(r"\bRETURNING\b", txt, re.I)
    return txt[:m.start()] if m else txt


def shell_clause(text, start, tail):
    """In a shell line a DELETE's clause also ends at the end of the quoted string it is in, and at the next -c."""
    q = None
    i = 0
    while i < start:
        c = text[i]
        if q is None and c in "'\"": q = c
        elif q == c: q = None
        elif q == '"' and c == "\\": i += 1
        i += 1
    if q:
        j = tail.find(q)
        if j >= 0: tail = tail[:j]
    m = re.search(r"\s(?:-c|--command)(?:\s|=)", tail)
    return tail[:m.start()] if m else tail


def delete_without_where(text, shell=False):
    """True if some DELETE FROM has no WHERE of its own (a WHERE in a CTE, a subquery, after the group or
    statement that holds the DELETE, or in RETURNING does not count)."""
    for m in DELETE_RE.finditer(text):
        tail = text[m.end():]
        if shell: tail = shell_clause(text, m.start(), tail)
        if not WHERE_RE.search(own_part(tail)): return True
    return False


def hits_in(text, shell=False):
    found = [n for n, rx in PATTERNS if rx.search(text)]
    if delete_without_where(text, shell):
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
    return re.compile("^" + out + "$", re.I)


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
    policy = sys.argv[3] if len(sys.argv) > 3 else repo   # old cases come from the policy dir
    inc = [glob_rx(g) for g in cfg["paths"]]
    exc = [glob_rx(e["glob"]) for e in cfg["exclude"]]
    r = subprocess.run(["git", "-C", repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                       capture_output=True, env={"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", "/tmp")})
    if r.returncode: print("COULD NOT CHECK: git ls-files failed", file=sys.stderr); return 2
    files = sorted(f for f in r.stdout.decode("utf-8", "replace").split("\0") if f
                   and any(x.match(f) for x in inc) and not any(x.match(f) for x in exc)
                   and (os.path.isfile(os.path.join(repo, f)) or os.path.islink(os.path.join(repo, f))))
    real_repo = os.path.realpath(repo)
    for f in files:
        full = os.path.join(repo, f)
        if os.path.islink(full):
            target = os.path.realpath(full)
            if not (target == real_repo or target.startswith(real_repo + os.sep)):
                print(f"COULD NOT CHECK: {f} is a symlink pointing outside the repo", file=sys.stderr); return 2
            if not os.path.isfile(target):
                print(f"COULD NOT CHECK: {f} is a symlink to something that is not a regular file (directory or missing)", file=sys.stderr); return 2
    print(LIMITS)
    print(f"scope: paths={cfg['paths']} exclude={[e['glob'] for e in cfg['exclude']]} files matched={len(files)}")
    if not files:
        print("COULD NOT CHECK: no file matches the configured paths (0 files scanned)", file=sys.stderr)
        print("  fix: set checks.destructive.paths to what this repo has, or mode off with a reason", file=sys.stderr); return 2
    old, bad_old, _ = load_old(policy)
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
            lines = text.split("\n")
            ln = 0
            while ln < len(lines):
                first, l = ln + 1, lines[ln]
                for k in range(ln, len(lines)):    # physical lines of this logical line: markers, in # comments only
                    h = lines[k].find("#")
                    for m in (MARKER_RE.finditer(lines[k][h:]) if h >= 0 else ()):
                        markers.setdefault(k + 1, []).append((bool(m.group(2)), lines[k].lstrip().startswith("#")))
                    if not lines[k].rstrip().endswith("\\") or k + 1 >= len(lines): break
                    l = l.rstrip()[:-1] + " " + lines[k + 1] if k == ln else l.rstrip()[:-1] + " " + lines[k + 1]
                ln = k + 1
                if not l.lstrip().startswith("#"): items.append((first, l))
        for ln, ms in markers.items():
            if any(not ok for ok, _ in ms): problems.append(f"{f}:{ln}: 'destructive-ok:' marker without a reason")
        for ln, s in items:
            units += 1
            found = hits_in(s, shell=not f.lower().endswith(".sql"))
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
