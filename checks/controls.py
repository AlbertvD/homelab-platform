#!/usr/bin/env python3
"""C7 controls come from the component library: scan the CURRENT content of the files under the configured
paths for hand-built UI controls. Used by checks/controls.sh. Exit 0 passed, 1 violation, 2 could not check.

  controls.py <repo> <config-json> [<policy-dir>]

`paths` are directory globs (src/**); the check picks the extensions itself. Excluded globs are removed first.
Rules, all on opening tags read by ONE reader (brace-, quote- and comment-aware, so `=>` or `>` inside a prop
does not end a tag early; a tag that is not valid JSX attribute syntax is dropped):
  raw-control      a lowercase <button>, <input>, <select> or <textarea> (an <input type="hidden"> written as a
                   literal is exempt: no look, no library replacement)
  handler-on-element   onClick, onMouseDown, onMouseUp, onPointerDown, onPointerUp, onKeyDown or onKeyUp on any
                   other lowercase tag
  role-button      role="button" on any other lowercase tag
  create-element   createElement('button'|'input'|'select'|'textarea') in .tsx .jsx .ts .js .mjs
  jsx-file         any .jsx file
One hit per tag. Files read: .tsx and .jsx for tags, plus .ts .js .mjs for createElement.

Limits (not detected, by design of a text scan; the same list is printed on every run):
  - a capitalised component with a handler (<Card onClick>) or a namespaced tag (<motion.button>) is not matched
  - comments and strings are matched (a <button> in a comment or a string is a hit); nothing is stripped
  - a marker or tag the reader cannot follow (an unclosed quote inside braces, a regex literal holding a brace)
    can hide a handler on a non-control tag; raw controls are still counted when their tag cannot be read
  - a handler spread in as {...props}, a role set through a variable and a control made in another way
  - anything outside the configured paths

A marker 'controls-ok: <reason>' allows one tag: in a comment-only line (// or {/* */}) directly above the
tag's first line, in a // or /* */ comment trailing on the tag's first line (as C2), or in a comment inside the
opening tag. A marker in a string, or without a reason, does not allow it (without a reason it is a problem).
A '//' in visible JSX text on the tag's line reads as a comment (as in C2), so a marker there allows the tag;
every added 'controls-ok:' line is listed in the run summary for the reviewer.
Old cases: platform-old-cases/controls.txt, read from the policy dir; the key is the opening-tag text with
whitespace collapsed, reported at the line of the '<'.
"""
import bisect, json, os, re, subprocess, sys, collections

CONTROLS = ("button", "input", "select", "textarea")
HANDLERS = {"onClick", "onMouseDown", "onMouseUp", "onPointerDown", "onPointerUp", "onKeyDown", "onKeyUp"}
TAG_RE = re.compile(r"<([a-z][a-z0-9]*)(?=[\s>/])")
ATTR_RE = re.compile(r"[A-Za-z_$][\w$:.-]*")
CE_RE = re.compile(r"createElement\(\s*(['\"`])(button|input|select|textarea)\1")
MARKER_RE = re.compile(r"controls-ok:(.*)", re.S)
TAG_FILES = (".tsx", ".jsx")
CE_FILES = (".tsx", ".jsx", ".ts", ".js", ".mjs")

LIMITS = ("limits: not detected: capitalised components with a handler (<Card onClick>), namespaced tags "
          "(<motion.button>), handlers spread in as {...props}, roles set through a variable; comments and strings "
          "are matched (a <button> in a comment is a hit); a regex literal or an unclosed quote the reader cannot "
          "follow can hide a handler on a non-control tag; anything outside the configured paths "
          "(see checks/controls.py header)")


def skip_template(t, i):
    """t[i] is a backtick; -> index after the closing one, or None. ${ } holds code."""
    n, i = len(t), i + 1
    while i < n:
        c = t[i]
        if c == "\\": i += 2; continue
        if c == "`": return i + 1
        if c == "$" and t.startswith("${", i):
            j = skip_braces(t, i + 1)
            if j is None: return None
            i = j; continue
        i += 1
    return None


def skip_braces(t, i):
    """t[i] is '{'; -> index after the matching '}', or None. Strings, templates and comments are skipped; a quote
    that is not closed on its line is taken as a plain character (JSX text such as "Don't" inside braces)."""
    n, depth = len(t), 0
    while i < n:
        c = t[i]
        if c == "{": depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0: return i + 1
        elif c in "'\"":
            j = i + 1
            while j < n and t[j] != "\n":
                if t[j] == "\\": j += 2; continue
                if t[j] == c: break
                j += 1
            if j < n and t[j] == c: i = j
        elif c == "`":
            j = skip_template(t, i)
            if j is not None: i = j - 1
        elif t.startswith("//", i):
            j = t.find("\n", i); i = (n if j < 0 else j) - 1
        elif t.startswith("/*", i):
            j = t.find("*/", i + 2)
            if j < 0: return None
            i = j + 1
        i += 1
    return None


def read_tag(t, start, name):
    """Read the opening tag whose '<' is at t[start]. -> (end, attrs, comments, ok): end = index after the '>'
    (or where reading stopped), attrs = {name: literal string or None}, comments = [(offset, text)]."""
    n = len(t)
    i = start + 1 + len(name)
    attrs, comments = {}, []
    while i < n:
        c = t[i]
        if c.isspace(): i += 1
        elif c == ">": return i + 1, attrs, comments, True
        elif c == "/":
            if i + 1 < n and t[i + 1] == ">": return i + 2, attrs, comments, True
            if t.startswith("//", i):
                j = t.find("\n", i); j = n if j < 0 else j
                comments.append((i, t[i:j])); i = j
            elif t.startswith("/*", i):
                j = t.find("*/", i + 2)
                if j < 0: return i, attrs, comments, False
                comments.append((i, t[i:j + 2])); i = j + 2
            else: return i, attrs, comments, False
        elif c == "{":
            j = skip_braces(t, i)
            if j is None: return i, attrs, comments, False
            i = j   # {...spread}
        else:
            m = ATTR_RE.match(t, i)
            if not m: return i, attrs, comments, False
            key, i = m.group(0), m.end()
            k = i
            while k < n and t[k].isspace(): k += 1
            if k < n and t[k] == "=":
                k += 1
                while k < n and t[k].isspace(): k += 1
                if k >= n: return k, attrs, comments, False
                if t[k] in "'\"":
                    j = t.find(t[k], k + 1)
                    if j < 0: return k, attrs, comments, False
                    attrs[key] = t[k + 1:j]; i = j + 1
                elif t[k] == "{":
                    j = skip_braces(t, k)
                    if j is None: return k, attrs, comments, False
                    inner = t[k + 1:j - 1].strip()
                    lit = re.fullmatch(r"(['\"])([^'\"\\\n]*)\1", inner)
                    attrs[key] = lit.group(2) if lit else None; i = j
                else: return k, attrs, comments, False
            else: attrs[key] = True; i = k if k > i else i
    return i, attrs, comments, False


def marker_reason(comment):
    """-> None (no marker), "" (marker without a reason) or the reason."""
    m = MARKER_RE.search(comment)
    if not m: return None
    r = m.group(1).strip()
    return re.sub(r"\*/\s*\}?\s*$", "", r).strip()


def trailing_comment(line):
    """The // or /* comment that starts on this line outside a quote, or None. An unclosed quote (an apostrophe in
    JSX text) gives None: better to miss a marker than to read one inside text."""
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


def load_old(repo):
    p = os.path.join(repo, "platform-old-cases", "controls.txt")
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


def scan_text(f, text, tag_file):
    """-> (hits, markers_problem_lines, allowed, exempt, tags_read). hits: [(line, rule, tagname, key text)]."""
    starts = [0] + [m.end() for m in re.finditer("\n", text)]
    lines = text.split("\n")
    line_of = lambda pos: bisect.bisect_right(starts, pos)
    hits, problems, allowed, exempt, nread = [], [], 0, 0, 0
    # markers: comment-only lines (valid above a tag) and every marker without a reason
    above = {}   # line number -> reason ("" none): comment-only lines, valid above a tag
    trail = {}   # line number -> reason: a comment after code on the line, valid for a tag starting on it (as C2)
    for ln, l in enumerate(lines, 1):
        s = l.strip()
        if s.startswith(("//", "/*", "{/*")):
            r = marker_reason(s)
            if r is None: continue
            if r == "": problems.append(f"{f}:{ln}: 'controls-ok:' marker without a reason")
            else: above[ln] = r
        elif "controls-ok:" in l:
            c = trailing_comment(l)
            r = marker_reason(c) if c else None
            if r == "": problems.append(f"{f}:{ln}: 'controls-ok:' marker without a reason")
            elif r: trail[ln] = r
    if tag_file:
        for m in TAG_RE.finditer(text):
            name, pos = m.group(1), m.start()
            end, attrs, comments, ok = read_tag(text, pos, name)
            if not ok and name not in CONTROLS: continue
            nread += 1
            ln = line_of(pos)
            ttxt = norm(text[pos:min(end, pos + 400)])
            rule = None
            if name in CONTROLS:
                if ok and name == "input" and attrs.get("type") == "hidden": exempt += 1; continue
                rule = "raw-control"
            elif ok:
                if any(k in HANDLERS for k in attrs): rule = "handler-on-element"
                elif attrs.get("role") == "button": rule = "role-button"
            if rule is None: continue
            in_tag = []
            for off, ctext in comments:
                r = marker_reason(ctext)
                if r == "": problems.append(f"{f}:{line_of(off)}: 'controls-ok:' marker without a reason")
                elif r: in_tag.append(r)
            if in_tag or ln - 1 in above or ln in trail: allowed += 1; continue
            hits.append((ln, rule, name, ttxt))
    for m in CE_RE.finditer(text):
        ln = line_of(m.start())
        if ln - 1 in above or ln in trail: allowed += 1; continue
        hits.append((ln, "create-element", m.group(2), norm(m.group(0))))
    return hits, problems, allowed, exempt, nread


def main():
    repo, cfg = sys.argv[1], json.loads(sys.argv[2])
    policy = sys.argv[3] if len(sys.argv) > 3 else repo   # old cases come from the policy dir
    inc = [glob_rx(g) for g in cfg["paths"]]
    exc = [glob_rx(e["glob"]) for e in cfg.get("exclude", [])]
    repl = cfg.get("replacements", {})
    for g in cfg["paths"]:   # second guard, the validator refuses these too
        if re.search(r"\*\.|\.(tsx|jsx|ts|js|mjs)$", g):
            print(f"COULD NOT CHECK: paths '{g}' names a file pattern; paths are directory globs, not file patterns (use src/**; the check picks the extensions)", file=sys.stderr); return 2
    r = subprocess.run(["git", "-C", repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                       capture_output=True, env={"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", "/tmp")})
    if r.returncode: print("COULD NOT CHECK: git ls-files failed", file=sys.stderr); return 2
    isf = lambda f: os.path.isfile(os.path.join(repo, f)) or os.path.islink(os.path.join(repo, f))
    matched = sorted(f for f in r.stdout.decode("utf-8", "replace").split("\0") if f and any(x.match(f) for x in inc) and isf(f))
    files = [f for f in matched if not any(x.match(f) for x in exc)]
    print(LIMITS)
    print(f"scope: paths={cfg['paths']} exclude={[e['glob'] for e in cfg.get('exclude', [])]} files matched={len(matched)} scanned={len(files)}")
    if not matched:
        print("COULD NOT CHECK: no file matches the configured paths (0 files scanned)", file=sys.stderr)
        print("  fix: set checks.controls.paths to what this repo has (directory globs such as src/**), or mode off with a reason", file=sys.stderr); return 2
    if not any(f.lower().endswith(TAG_FILES) for f in files):
        print("COULD NOT CHECK: no .tsx or .jsx file is left under the configured paths after exclude (nothing to check)", file=sys.stderr)
        print("  fix: check paths and exclude in checks.controls", file=sys.stderr); return 2
    real_repo = os.path.realpath(repo)
    for f in files:
        full = os.path.join(repo, f)
        if os.path.islink(full):
            target = os.path.realpath(full)
            if not (target == real_repo or target.startswith(real_repo + os.sep)):
                print(f"COULD NOT CHECK: {f} is a symlink pointing outside the repo", file=sys.stderr); return 2
            if not os.path.isfile(target):
                print(f"COULD NOT CHECK: {f} is a symlink to something that is not a regular file (directory or missing)", file=sys.stderr); return 2
    old, bad_old = load_old(policy)
    problems, hits, allowed, exempt, nread, nfiles = list(bad_old), collections.OrderedDict(), 0, 0, 0, 0
    for f in files:
        low = f.lower()
        tag_file = low.endswith(TAG_FILES)
        if not (tag_file or low.endswith(CE_FILES)): continue
        try: text = open(os.path.join(repo, f), encoding="utf-8", errors="replace").read()
        except OSError as e: print(f"COULD NOT CHECK: cannot read {f}: {e}", file=sys.stderr); return 2
        nfiles += 1
        h, pr, al, ex, nr = scan_text(f, text, tag_file)
        problems += pr; allowed += al; exempt += ex; nread += nr
        if low.endswith(".jsx"): h.insert(0, (1, "jsx-file", "jsx", ".jsx file"))
        for ln, rule, name, txt in h: hits.setdefault((f, txt), []).append((ln, rule, name))
    by_rule = collections.Counter(rule for v in hits.values() for _, rule, _ in v)
    for (f, txt), occ in hits.items():
        listed = old.get((f, txt), 0)
        if len(occ) > listed:
            ln, rule, name = occ[0]
            extra = len(occ) - listed
            hint = f"  -> {repl[name]}" if name in repl else ""
            problems.append(f"{f}:{ln}: [{rule}] {txt[:140]}" + ("..." if len(txt) > 140 else "")
                            + (f"  ({extra} more than the {listed} listed)" if listed else "") + hint
                            + f"\n      key (copy into platform-old-cases/controls.txt): {txt}")
    print(f"scanned {nfiles} files, {nread} tags read; hits={sum(len(v) for v in hits.values())} allowed by marker={allowed}; "
          f"hidden inputs exempt: {exempt}; by rule={dict(by_rule)}")
    for (f, txt), n in old.items():
        have = len(hits.get((f, txt), []))
        if have < n: print(f"note: old case listed {n}, present {have}: shrink or remove it in platform-old-cases/controls.txt: {f}: {txt[:100]}")
    if problems:
        print(f"FAIL: {len(problems)} hand-built control(s) not allowed:", file=sys.stderr)
        for p in problems[:50]: print("  " + p, file=sys.stderr)
        print("  fix: use the component library; or for a reviewed case add 'controls-ok: <reason>' in a comment-only line directly above"
              " the tag, trailing on its line, or in a comment inside the tag; or list an existing one in platform-old-cases/controls.txt", file=sys.stderr)
        return 1
    print(f"PASS: no new hand-built controls in {nfiles} files ({sum(old.values()) if old else 0} old cases listed)")
    return 0


sys.exit(main())
