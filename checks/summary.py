#!/usr/bin/env python3
"""The top of the run summary: what this run enforces, and what the change under test touched.

  summary.py --app <checked-out repo> --policy-dir <policy dir> --event-file <event.json> [--policy-sha <sha>]

Prints markdown on stdout. The caller sends it to $GITHUB_STEP_SUMMARY and nowhere else (checks/gate-run.sh);
it is never printed to the job log, where the runner would read lines such as '::set-output' as commands.
Everything that comes from the branch (file names, added lines, and, on a push to the default branch, the
policy text itself) is shown only inside a fenced block whose fence is longer than any backtick run in it,
with control characters escaped, one line at most 200 characters, and at most 100 lines per block; the rest
is counted ("N more"). A branch therefore cannot close the fence and draw its own table or heading.

Compared: a pull request against its base (base...HEAD), a push against the event's 'before'. Where no
comparison can be made (new branch, unknown or rewritten 'before', other events) the summary says so; it never
shows an empty list as if nothing had changed.

Listed paths (the belt's floor plus the platform's own files): package.json, bun.lock, bun.lockb, bunfig.toml,
.npmrc, tsconfig*.json and .gitattributes in any directory, anything under a node_modules directory, and
at the repository root platform.config.json, .gitleaksignore, .gitleaks.toml, platform-old-cases/**,
.github/workflows/** and .husky/**. The policy config's optional summary_paths only adds globs (a glob without
'/' matches in any directory). Added lines holding 'destructive-ok:', 'controls-ok:', 'db-error-ok:' or '@ts-nocheck' are listed from every file.
The diff is read with --text --no-ext-diff --no-textconv --no-renames, so a branch's .gitattributes ('-diff',
'binary', textconv) cannot hide an added line.

Exit 0, or 2 (usage or an unreadable input; the message never repeats branch text).
"""
import json, os, re, subprocess, sys, tempfile

MAX_COL = 200
MAX_LINES = 100
MAX_KEEP = 5000
MARKERS = ("destructive-ok:", "controls-ok:", "db-error-ok:", "@ts-nocheck")
HERE = os.path.dirname(os.path.abspath(__file__))
ANY_DEPTH = ["package.json", "bun.lock", "bun.lockb", "bunfig.toml", ".npmrc", "tsconfig*.json", ".gitattributes"]
ROOT_ONLY = ["platform.config.json", ".gitleaksignore", ".gitleaks.toml", "platform-old-cases/**", ".github/workflows/**", ".husky/**"]
ZERO = "0" * 40

def stop(msg):
    print(f"COULD NOT SUMMARIZE: {msg}", file=sys.stderr); sys.exit(2)

def show(s):
    """One printable, length-capped line: control and non-printable characters become escapes."""
    out = []
    for ch in s:
        if ch == "\\": out.append("\\\\")
        elif ch.isprintable(): out.append(ch)
        elif ord(ch) < 256: out.append("\\x%02x" % ord(ch))
        else: out.append("\\u%04x" % ord(ch))
    t = "".join(out)
    return t if len(t) <= MAX_COL else t[:MAX_COL - 3] + "..."

def fence(lines):
    """A fenced block of already-escaped lines: longer fence than any backtick run, capped line count."""
    shown = [l if len(l) <= MAX_COL else l[:MAX_COL - 3] + "..." for l in lines[:MAX_LINES]]
    more = len(lines) - len(shown)
    runs = [len(m) for l in shown for m in re.findall(r"`+", l)]
    f = "`" * max(3, (max(runs) if runs else 0) + 1)
    body = shown + ([f"... {more} more not shown"] if more > 0 else [])
    return "\n".join([f + "text", *body, f])

def glob_re(pat):
    anywhere = "/" not in pat
    i, out = 0, ""
    while i < len(pat):
        if pat.startswith("**/", i): out += "(?:.*/)?"; i += 3
        elif pat.startswith("**", i): out += ".*"; i += 2
        elif pat[i] == "*": out += "[^/]*"; i += 1
        elif pat[i] == "?": out += "[^/]"; i += 1
        else: out += re.escape(pat[i]); i += 1
    return re.compile(("(?:.*/)?" if anywhere else "") + out + r"\Z", re.S)

def watched_matcher(extra):
    pats = [glob_re(p) for p in ANY_DEPTH + ROOT_ONLY + list(extra)]
    def match(path):
        return "node_modules" in path.split("/") or any(p.match(path) for p in pats)
    return match

_home = tempfile.mkdtemp()
GIT_ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": _home, "LANG": "C", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}
def git(app, *args, **kw):
    return subprocess.run(["git", "-C", app, "-c", "core.quotepath=off", *args], env=GIT_ENV, capture_output=True, **kw)

def no_dups(pairs):
    d = {}
    for k, v in pairs:
        if k in d: raise ValueError("duplicate key")
        d[k] = v
    return d

def read_event(path):
    try:
        with open(path, encoding="utf-8") as f: e = json.load(f, object_pairs_hook=no_dups)
    except (ValueError, OSError): stop("the event file cannot be read")
    if not isinstance(e, dict): stop("the event file is not a JSON object")
    return e

def hex40(v): return isinstance(v, str) and re.fullmatch(r"[0-9a-f]{40}", v) is not None

def comparison(event, app):
    """-> (description, diff args or None, problem or None)"""
    pr = event.get("pull_request")
    if isinstance(pr, dict):
        base = (pr.get("base") or {}).get("sha") if isinstance(pr.get("base"), dict) else None
        if not hex40(base): return "pull request", None, "the event has no usable base.sha"
        if git(app, "cat-file", "-e", base + "^{commit}").returncode != 0:
            return f"pull request against {base[:12]}", None, f"the base commit {base[:12]} is not in this clone (fetch-depth 0 missing?)"
        return f"pull request: {base[:12]}...HEAD", [base + "...HEAD"], None
    if "after" in event and "ref" in event:
        before = event.get("before")
        if not hex40(before) or before == ZERO:
            return "push", None, "this push has no previous commit (new branch or first push)"
        if git(app, "cat-file", "-e", before + "^{commit}").returncode != 0:
            return "push", None, f"the previous tip {before[:12]} is not in this clone"
        if git(app, "merge-base", "--is-ancestor", before, "HEAD").returncode != 0:
            return "push", None, f"the previous tip {before[:12]} is not an ancestor of the checked-out commit (force push or rewritten history)"
        return f"push: {before[:12]}..HEAD", [before, "HEAD"], None
    return "this event", None, None

def parse_added(stdout):
    """Yield (path, new line number, text) for every added line of a unified diff with -U0."""
    path = None; old_left = new_left = 0; cur = 0
    for raw in stdout:
        line = raw[:-1] if raw.endswith(b"\n") else raw
        if old_left > 0 or new_left > 0:
            if line.startswith(b"\\"): continue
            c = line[:1]
            if c == b"+":
                new_left -= 1
                if path is not None: yield path, cur, line[1:].decode("utf-8", "replace")
                cur += 1
            elif c == b"-": old_left -= 1
            else: old_left -= 1; new_left -= 1; cur += 1
            continue
        if line.startswith(b"+++ "):
            p = line[4:].decode("utf-8", "replace")
            if p == "/dev/null": path = None
            else:
                if p.startswith('"') and p.endswith('"') and len(p) >= 2: p = p[1:-1]
                path = p[2:] if p[:2] in ("a/", "b/") else p
        elif line.startswith(b"@@ "):
            m = re.match(rb"@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", line)
            if m:
                old_left = int(m.group(1)) if m.group(1) is not None else 1
                cur = int(m.group(2)); new_left = int(m.group(3)) if m.group(3) is not None else 1
                if new_left == 0: cur += 1

def count_entries(path):
    n = 0
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for l in f:
                t = l.strip()
                if t and not t.startswith("#"): n += 1
    except OSError: return None
    return n

def main():
    a = sys.argv[1:]; opt = {}
    i = 0
    while i < len(a):
        if a[i] in ("--app", "--policy-dir", "--event-file", "--policy-sha") and i + 1 < len(a): opt[a[i]] = a[i + 1]; i += 2
        else: stop("usage: summary.py --app <dir> --policy-dir <dir> --event-file <json> [--policy-sha <sha>]")
    for k in ("--app", "--policy-dir", "--event-file"):
        if k not in opt: stop(f"{k} is required (the event file says what to compare)" if k == "--event-file" else f"{k} is required")
    app, pdir = os.path.abspath(opt["--app"]), os.path.abspath(opt["--policy-dir"])
    if not os.path.isdir(app) or not os.path.isdir(pdir): stop("--app and --policy-dir must be directories")
    event = read_event(opt["--event-file"])
    r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "validate-config.py"), pdir, "--all-json"], capture_output=True, text=True)
    if r.returncode != 0: stop("the policy config is not valid (checks/validate-config.py says why)")
    cfg = json.loads(r.stdout); checks = cfg["checks"]; extra = cfg["summary_paths"]
    sha = opt.get("--policy-sha", "")
    out = ["## Gate: what this run enforces", ""]
    if hex40(sha): out += [f"Policy commit: `{sha}`. The checks obey this commit's `platform.config.json`, `.gitleaksignore` and `platform-old-cases/`, never the branch's own copy.", ""]
    # ---- settings (policy text: shown fenced, because on a push to the default branch it is the pushed commit) ----
    L = []
    for name in ("secrets", "destructive", "build", "controls", "dberrors", "rules", "access"):
        c = checks[name]
        L.append(f"{name:<12}{c['mode']}")
        if c["mode"] == "off": L.append(f"  reason: {show(c['reason'])}")
        if name == "secrets" and c["mode"] == "enforce": L.append(f"  allowlist entries: {len(c['allow'])}")
        if name == "destructive" and c["mode"] == "enforce":
            L.append("  paths: " + ", ".join(show(p) for p in c["paths"]))
            if c["exclude"]: L.append("  excluded: " + ", ".join(show(e["glob"]) for e in c["exclude"]))
        if name in ("controls", "dberrors") and c["mode"] == "enforce":
            if name == "dberrors": L.append("  projects: " + ", ".join(show(p) for p in c["projects"]))
            L.append("  paths: " + ", ".join(show(p) for p in c["paths"]))
            if c["exclude"]: L.append("  excluded: " + ", ".join(show(e["glob"]) for e in c["exclude"]))
        if name == "access" and c["mode"] == "enforce":
            L.append("  migrations: " + show(c["migrations"]) + "; schemas: " + (", ".join(show(x) for x in c["schemas"]) if "schemas" in c else "(from supabase/config.toml, else public)")
                     + "; apply twice from: " + (show(c["twice_from"]) if "twice_from" in c else "off") + f"; known cases: {len(c['known'])}")
        if name == "build" and c["mode"] == "enforce":
            L.append("  projects: " + (", ".join(show(p) for p in c["projects"]) or "(found automatically)"))
            L.append("  commands, in order:")
            L += [f"    {n}. {show(cmd)}" for n, cmd in enumerate(c["commands"], 1)]
    n = count_entries(os.path.join(pdir, ".gitleaksignore"))
    L.append(f"old cases: .gitleaksignore: {0 if n is None else n} fingerprints")
    oc = os.path.join(pdir, "platform-old-cases")
    files = []
    if os.path.isdir(oc):
        for root, _, fs in os.walk(oc):
            for f in sorted(fs): files.append(os.path.relpath(os.path.join(root, f), pdir))
    for f in sorted(files): L.append(f"old cases: {show(f)}: {count_entries(os.path.join(pdir, f))} entries")
    if not files: L.append("old cases: platform-old-cases/: none")
    L.append("summary_paths added by the policy: " + (", ".join(show(p) for p in extra) or "none"))
    out += [fence(L), ""]
    # ---- the change ----
    desc, dargs, problem = comparison(event, app)
    if problem:
        out += ["## Changes: COULD NOT COMPARE", "", f"Could not compare ({problem}). Nothing below says the change is clean: look at the diff yourself.", ""]
    elif dargs is None:
        out += ["## Changes", "", f"No comparison for {desc} (it is not a push or a pull request): no changed-files list.", ""]
    else:
        flags = ["--text", "--no-ext-diff", "--no-textconv", "--no-renames"]
        ns = git(app, "diff", *flags, "-z", "--name-status", *dargs)
        if ns.returncode != 0:
            out += ["## Changes: COULD NOT COMPARE", "", "Could not compare (git diff failed). Nothing below says the change is clean.", ""]
        else:
            parts = ns.stdout.split(b"\0"); changed = []
            for j in range(0, len(parts) - 1, 2):
                changed.append((parts[j].decode("utf-8", "replace"), parts[j + 1].decode("utf-8", "replace")))
            match = watched_matcher(extra)
            hits = sorted((p, s) for s, p in changed if match(p))
            out += [f"## Changes ({desc})", "", f"{len(changed)} file(s) changed; watched paths among them: {len(hits)} (policy files, workflows, manifests, lockfiles, typescript settings, attributes, hooks):", ""]
            out += [fence([show(f"{s[:1]} {p}") for p, s in hits] if hits else ["(none)"]), ""]
            proc = subprocess.Popen(["git", "-C", app, "-c", "core.quotepath=off", "diff", *flags, "-U0", *dargs], env=GIT_ENV, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            found = []; total = 0
            for p, ln, text in parse_added(proc.stdout):
                if any(m in text for m in MARKERS):
                    total += 1
                    if len(found) < MAX_KEEP: found.append(show(f"{p}:{ln}: {text.strip()}"))
            proc.stdout.close()
            if proc.wait() != 0:
                out += ["**Could not read the added lines** (git diff failed); the list below is incomplete.", ""]
            out += [f"Added lines that switch a check off or skip typechecking (`destructive-ok:`, `controls-ok:`, `db-error-ok:` or the nocheck marker): {total}", ""]
            out += [fence(found if found else ["(none)"]), ""]
    sys.stdout.write("\n".join(out) + "\n")
    return 0

sys.exit(main())
