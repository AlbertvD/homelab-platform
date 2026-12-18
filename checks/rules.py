#!/usr/bin/env python3
"""C8 rules: a repo that opts in carries exactly the platform's rule files. Also the one list of templates the
installer (install-rules.sh) and the check share, so the two cannot disagree.

  rules.py check <repo-dir>            compare <repo>/.claude/rules/platform (committed blobs at HEAD) with
                                       templates/rules of the platform checkout this script sits in. Exit 0/1/2.
  rules.py templates [--require-clean] print the platform commit, then "<name>" per template, one per line.
                                       --require-clean: refuse uncommitted or untracked changes under templates/rules.

Both sides are read as committed git objects under a clean environment (as C1): worktree bytes, line-ending
filters and uncommitted changes are never looked at. Stated limit: an uncommitted edit of a rule file is not seen.
The set is compared whole: a missing directory, a missing template, an extra file (also in a subdirectory), a
differing blob and any entry that is a symlink or not a regular file are each red. The stamp (.platform-version, a
40-hex commit id, written by the installer) is printed, never compared: a pin that moved with the rules unchanged is
not a violation. A stamp that is missing or malformed means the install is broken: exit 2.
Also red (T26 fix 1): a path anywhere in the HEAD tree that case-folds to .claude, .claude/rules or .claude/rules/platform
(or lies under one) without being that exact path (on a case-insensitive disk it lands in the same folder and loads as a
rule); `working-tree-encoding`, `filter` or `ident` set by .gitattributes on any file in the folder (`git check-attr
--source=HEAD`; plain `eol` is allowed); a committed .claude/settings.json or settings.local.json (found by case-folded
name) with ANY `claudeMdExcludes` entry: Claude Code matches those patterns "against absolute file paths using glob
syntax" and says no more, so no pattern can be judged safe. Not visible: user, local (uncommitted) and managed settings,
and settings files in subfolders (e.g. src/.claude/settings.json; they apply only when Claude starts there).
.platform-version is not loaded as a rule: Claude Code discovers .md files under .claude/rules/.
"""
import fnmatch, json, os, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]          # the platform checkout this script belongs to
TPL = "templates/rules"
DEST = ".claude/rules/platform"
STAMP = ".platform-version"
NAME = re.compile(r"[A-Za-z0-9._-]+\.md")
REGULAR = ("100644", "100755")
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin:" + os.environ.get("CLEAN_EXTRA_PATH", ""), "HOME": os.environ.get("HOME", "/tmp"),
       "LANG": "C", "TMPDIR": os.environ.get("TMPDIR", "/tmp")}

def stop(msg):
    print(f"COULD NOT CHECK: {msg}", file=sys.stderr); sys.exit(2)

def git(root, *args, check=True):
    r = subprocess.run(["git", "-C", str(root), *args], env=ENV, capture_output=True)
    if check and r.returncode != 0:
        stop(f"git {args[0]} failed in {root}: {r.stderr.decode(errors='replace').strip()[:200]}")
    return r

def ls_tree(root, *args):
    """-> list of (mode, type, sha, path) for git ls-tree -z HEAD <args>."""
    r = git(root, "ls-tree", "-z", *args)
    out = []
    for rec in r.stdout.split(b"\0"):
        if not rec: continue
        meta, _, path = rec.partition(b"\t")
        mode, typ, sha = meta.decode().split()
        out.append((mode, typ, sha, path.decode(errors="surrogateescape")))
    return out

def show(s):
    """Branch text printed in a message: control characters escaped, length capped."""
    s = "".join(c if c.isprintable() else f"\\x{ord(c):02x}" for c in s.encode("utf-8", "replace").decode("utf-8", "replace"))
    return s if len(s) <= 120 else s[:117] + "..."

def platform():
    """-> (sha, {name: blob sha}) of the platform checkout, committed state at HEAD."""
    top = git(ROOT, "rev-parse", "--show-toplevel", check=False)
    if top.returncode != 0 or os.path.realpath(top.stdout.decode().strip()) != os.path.realpath(ROOT):
        stop(f"{ROOT} is not the top of a git checkout of the platform (the rule files are read as committed objects, and the stamp is a commit id)")
    sha = git(ROOT, "rev-parse", "HEAD").stdout.decode().strip()
    if not re.fullmatch(r"[0-9a-f]{40}", sha): stop("the platform checkout has no commit")
    ents = ls_tree(ROOT, "HEAD", "--", TPL + "/")
    if not ents: stop(f"{TPL}/ has no committed files in the platform checkout at {sha} (the platform has no rule templates)")
    names = {}
    for mode, typ, bsha, path in ents:
        n = path[len(TPL) + 1:]
        if typ != "blob" or mode != "100644" or not NAME.fullmatch(n):
            stop(f"{TPL}/{show(n)} is not a plain .md file (templates/rules is a flat set of regular .md files)")
        names[n] = bsha
    return sha, names

TARGETS = (".claude", ".claude/rules", DEST)
def case_variants(repo):
    out = []
    r = git(repo, "ls-tree", "-r", "--name-only", "-z", "HEAD")
    for path in r.stdout.decode(errors="surrogateescape").split("\0"):
        parts = path.split("/")
        for k in range(1, min(3, len(parts)) + 1):
            pre = "/".join(parts[:k])
            if pre.casefold() == TARGETS[k - 1].casefold() and pre != TARGETS[k - 1]:
                out.append(f"{show(path)}: its folder '{show(pre)}' is a case variant of '{TARGETS[k - 1]}' (it lands in the same folder on a case-insensitive disk and would load as a rule)")
                break
    return list(dict.fromkeys(out))

BAD_ATTRS = ("working-tree-encoding", "filter", "ident")
def bad_attrs(repo, files):
    out = []
    if not files: return out
    r = git(repo, "check-attr", "--source=HEAD", "-z", "-a", "--", *files)
    f = r.stdout.decode(errors="surrogateescape").split("\0")
    for i in range(0, len(f) - 2, 3):
        path, attr, val = f[i], f[i + 1], f[i + 2]
        if attr in BAD_ATTRS and val not in ("unspecified", "unset"):
            out.append(f"{show(path[len(DEST) + 1:])}: .gitattributes sets {attr} on it (the checked-out file would not be the committed bytes; only plain eol is allowed)")
    return out

SETTINGS = (".claude/settings.json", ".claude/settings.local.json")
def excludes(repo):
    """claudeMdExcludes in the committed project-layer settings -> (broken, reds). ANY entry is red: Claude Code matches
    them "against absolute file paths using glob syntax" (and says no more), so no pattern can be judged safely. The
    files are found by case-folded name, because on a case-insensitive disk .claude/Settings.json is the same file."""
    broken, reds = [], []
    r = git(repo, "ls-tree", "-r", "-z", "HEAD")
    files = []
    for rec in r.stdout.split(b"\0"):
        if not rec: continue
        meta, _, path = rec.partition(b"\t")
        mode, typ, sha = meta.decode().split()
        path = path.decode(errors="surrogateescape")
        if path.casefold() in SETTINGS: files.append((mode, typ, sha, path))
    for mode, typ, sha, fn in files:
        if mode not in REGULAR or typ != "blob":
            broken.append(f"{show(fn)} is not a regular file, so claudeMdExcludes cannot be judged"); continue
        try: data = json.loads(git(repo, "cat-file", "blob", sha).stdout.decode())
        except ValueError: broken.append(f"{show(fn)} is not valid JSON, so claudeMdExcludes cannot be judged"); continue
        if not isinstance(data, dict) or "claudeMdExcludes" not in data: continue
        ex = data["claudeMdExcludes"]
        if not isinstance(ex, list) or not all(isinstance(x, str) for x in ex):
            broken.append(f"{show(fn)}: claudeMdExcludes is not a list of strings, so it cannot be judged"); continue
        if ex: reds.append(f"{show(fn)}: claudeMdExcludes has {len(ex)} entr{'y' if len(ex) == 1 else 'ies'}; any entry could exclude the files in {DEST}/ (so Claude may not load them), so none is allowed in a committed project-layer file")
    return broken, reds

def cmd_templates(a):
    sha, names = platform()
    if "--require-clean" in a:
        st = git(ROOT, "status", "--porcelain=v1", "-z", "-uall", "--", TPL).stdout
        if st: stop(f"uncommitted or untracked changes under {TPL}/ in the platform checkout: commit them first (the stamp names a commit, so the copies must be that commit's)")
    print(sha)
    for n in sorted(names): print(n)
    return 0

def cmd_check(a):
    if len(a) != 1: stop("usage: rules.py check <repo-dir>")
    repo = a[0]
    psha, tpl = platform()
    reds, broken = [], []
    fixed = f"run checks/install-rules.sh <repo-dir> from homelab-platform at {psha}, and commit {DEST}/"
    # the three ancestors: a symlink anywhere on the way is red (a symlink can point at identical bytes elsewhere)
    for p in (".claude", ".claude/rules", DEST):
        e = ls_tree(repo, "HEAD", "--", p)
        if not e:
            reds.append(f"{DEST}: missing (the directory is not in the commit; '{p}' is absent)"); break
        mode, typ, _, _ = e[0]
        if mode == "120000": reds.append(f"{p}: is a symlink; it must be a real directory"); break
        if typ != "tree": reds.append(f"{p}: is not a directory"); break
    else:
        reds += case_variants(repo)
        have = ls_tree(repo, "-r", "HEAD", "--", DEST + "/")
        stamp = None
        seen = set()
        for mode, typ, bsha, path in have:
            rel = path[len(DEST) + 1:]
            seen.add(rel)
            if mode not in REGULAR or typ != "blob":
                reds.append(f"{show(rel)}: is a {'symlink' if mode == '120000' else 'submodule' if mode == '160000' else 'non-regular entry'}, not a regular file")
            if rel == STAMP:
                if mode in REGULAR: stamp = bsha
            elif "/" in rel: reds.append(f"{show(rel)}: extra file in a subdirectory (the set is flat)")
            elif rel not in tpl: reds.append(f"{show(rel)}: extra file, not a template at the platform commit (an orphan of a removed or renamed rule?)")
            elif mode in REGULAR and bsha != tpl[rel]: reds.append(f"{show(rel)}: differs from the platform's template")
        for n in sorted(tpl):
            if n not in seen: reds.append(f"{n}: missing")
        reds += bad_attrs(repo, [DEST + "/" + s for s in sorted(seen)])
        b2, r2 = excludes(repo)
        reds += r2; broken += b2
        if STAMP not in seen: broken.append(f"{STAMP} (the stamp) is missing")
        elif stamp is not None:
            body = git(repo, "cat-file", "blob", stamp).stdout
            try: txt = body.decode("ascii")
            except UnicodeDecodeError: txt = ""
            if not re.fullmatch(r"[0-9a-f]{40}\n?", txt): broken.append(f"{STAMP} (the stamp) is not one 40-character lower-case commit id")
            else: print(f"stamp: rules were installed from homelab-platform at {txt.strip()}; platform templates here are at {psha}")
    for r in reds[:30]: print(f"FAIL: {r}", file=sys.stderr)
    if len(reds) > 30: print(f"FAIL: ... and {len(reds) - 30} more", file=sys.stderr)
    for b in broken: print(f"COULD NOT CHECK: the install is broken: {b}", file=sys.stderr)
    if reds or broken:
        print(f"  fix: {fixed}", file=sys.stderr)
        return 2 if broken else 1
    print(f"PASS: {DEST}/ holds exactly the {len(tpl)} platform rule files, byte for byte (platform commit {psha})")
    return 0

if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] not in ("check", "templates"): stop("usage: rules.py check <repo-dir> | templates [--require-clean]")
    sys.exit(cmd_check(sys.argv[2:]) if sys.argv[1] == "check" else cmd_templates(sys.argv[2:]))
