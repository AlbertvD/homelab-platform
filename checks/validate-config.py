#!/usr/bin/env python3
"""Validate <repo>/platform.config.json. The platform's own copy; never run a caller's.

  validate-config.py <repo-dir>                  print run.<check>=true|false and effective settings
  validate-config.py <repo-dir> --check NAME --json   print that check's settings as JSON
  validate-config.py <repo-dir> --github-output  print run_<check>=true|false (secrets, destructive, build, controls, dberrors, rules, access) (gate-run.sh reads this)
  validate-config.py <repo-dir> --all-json       print {"checks": effective settings per check, "summary_paths": [...]} (the run summary)
  validate-config.py <repo-dir> --block [--policy-sha SHA]   a short markdown "already enforced by the gate" block
<repo-dir> is the POLICY dir (the default branch's copy), never the checked-out branch.
Exit 0 valid, 2 invalid/missing (could not check). Unknown keys anywhere = 2.
checks.controls (C7), checks.dberrors (C6), checks.rules (C8) and checks.access (C3) are optional: absent means off with the reason "not configured"; enforce needs paths
(C6 also needs projects: the tsconfig files its TypeScript programs are built from).
summary_paths (optional, top level): extra globs the run summary lists when a change touches them; it only adds to the built-in list.
"""
import json, os, re, sys

DEFAULT_PATHS = ["supabase/migrations/**", "**/*.sql", "**/*.sh", "scripts/**", ".github/workflows/**"]
CHECKS = {
    "secrets": {"mode", "reason", "allow"},
    "destructive": {"mode", "reason", "paths", "exclude"},
    "build": {"mode", "reason", "commands", "projects", "not_projects", "node", "bun", "tests"},
    "controls": {"mode", "reason", "paths", "exclude", "replacements"},
    "dberrors": {"mode", "reason", "root", "projects", "paths", "exclude", "handlers", "notifiers"},
    "rules": {"mode", "reason"},
    "access": {"mode", "reason", "schemas", "migrations", "twice_from", "known"},
}
FILE_GLOB = re.compile(r"\*\.|\.(tsx|jsx|ts|js|mjs)$")   # paths of C7 are directory globs (T22 v1.2); exclude may use file patterns
OPTIONAL = {"controls": {"mode": "off", "reason": "not configured"}, "dberrors": {"mode": "off", "reason": "not configured"},
            "rules": {"mode": "off", "reason": "not configured"}, "access": {"mode": "off", "reason": "not configured"}}   # absent = off (T22 F1: a required key would deadlock the pin bump)
errors = []
def err(m): errors.append(m)

def nonempty_str(v): return isinstance(v, str) and v.strip() != ""

def str_list(v, where, min_len=0):
    if not isinstance(v, list) or not all(nonempty_str(x) for x in v):
        err(f"{where} must be a list of non-empty strings"); return []
    if len(v) < min_len: err(f"{where} needs at least {min_len} entry")
    return v

def reasoned(v, where, key):
    out = []
    if not isinstance(v, list): err(f"{where} must be a list"); return out
    for i, e in enumerate(v):
        if not isinstance(e, dict) or set(e) - {key, "reason"}:
            err(f"{where}[{i}] must be an object with only '{key}' and 'reason'"); continue
        if not nonempty_str(e.get(key)) or not nonempty_str(e.get("reason")):
            err(f"{where}[{i}] needs a non-empty '{key}' and a non-empty 'reason'"); continue
        out.append({key: e[key], "reason": e["reason"]})
    return out

RULE_ID = re.compile(r"[A-Za-z0-9._-]+")
COMMIT_ID = re.compile(r"[0-9a-f]{40}")

def allow_entries(v, where):
    """C1 allowlist: exactly the keys reason, rules, commits. Anything else is refused (the entries are turned
    into a gitleaks config by checks/gl-config.py, which writes only rules and commits)."""
    out = []
    if not isinstance(v, list): err(f"{where} must be a list of {{reason, rules, commits}} objects"); return out
    for i, e in enumerate(v):
        w = f"{where}[{i}]"
        if not isinstance(e, dict): err(f"{w} must be an object with exactly 'reason', 'rules' and 'commits'"); continue
        for k in set(e) - {"reason", "rules", "commits"}: err(f"{w}: unknown key '{k}' (only 'reason', 'rules' and 'commits' are allowed)")
        ok = set(e) <= {"reason", "rules", "commits"}
        if not nonempty_str(e.get("reason")): err(f"{w}: needs a non-empty 'reason'"); ok = False
        rules, commits = e.get("rules"), e.get("commits")
        if not isinstance(rules, list) or not rules or not all(isinstance(x, str) and RULE_ID.fullmatch(x) for x in rules):
            err(f"{w}: 'rules' must be a non-empty list of rule ids (letters, digits, '.', '_', '-')"); ok = False
        if not isinstance(commits, list) or not commits or not all(isinstance(x, str) and COMMIT_ID.fullmatch(x) for x in commits):
            err(f"{w}: 'commits' must be a non-empty list of full 40-character lower-case hex commit ids"); ok = False
        if ok: out.append({"reason": e["reason"], "rules": list(rules), "commits": list(commits)})
    return out

def no_dups(pairs):
    d = {}
    for k, v in pairs:
        if k in d: raise ValueError(f"duplicate key '{k}'")
        d[k] = v
    return d

def load(repo):
    path = os.path.join(repo, "platform.config.json")
    if not os.path.isfile(path):
        err("platform.config.json not found in the repo root"); return None
    try:
        with open(path, encoding="utf-8") as f: return json.load(f, object_pairs_hook=no_dups)
    except (ValueError, OSError) as e:
        err(f"platform.config.json is not valid JSON: {e}"); return None

def effective(cfg):
    res = {}
    if not isinstance(cfg, dict): err("config must be a JSON object"); return res
    for k in set(cfg) - {"version", "checks", "summary_paths"}: err(f"unknown top-level key '{k}'")
    if type(cfg.get("version")) is not int or cfg.get("version") != 1: err("'version' must be 1")
    if "summary_paths" in cfg: str_list(cfg["summary_paths"], "summary_paths")
    checks = cfg.get("checks")
    if not isinstance(checks, dict): err("'checks' must be an object"); return res
    for k in set(checks) - set(CHECKS): err(f"unknown check '{k}' (known: {', '.join(sorted(CHECKS))})")
    for name, allowed in CHECKS.items():
        c = checks.get(name)
        if c is None and name in OPTIONAL: res[name] = dict(OPTIONAL[name]); continue
        if c is None: err(f"checks.{name} is missing (set it to enforce, or off with a reason)"); continue
        if not isinstance(c, dict): err(f"checks.{name} must be an object"); continue
        for k in set(c) - allowed: err(f"checks.{name}: unknown key '{k}'")
        mode = c.get("mode")
        if mode not in ("enforce", "off"): err(f"checks.{name}.mode must be 'enforce' or 'off', got {mode!r}"); continue
        out = {"mode": mode}
        if mode == "off":
            if not nonempty_str(c.get("reason")): err(f"checks.{name}: mode 'off' needs a non-empty 'reason'")
            else: out["reason"] = c["reason"]
        elif "reason" in c and not nonempty_str(c["reason"]): err(f"checks.{name}.reason must be non-empty if given")
        w = f"checks.{name}"
        if name == "secrets":
            out["allow"] = allow_entries(c.get("allow", []), w + ".allow")
        if name == "destructive":
            out["paths"] = str_list(c["paths"], w + ".paths", 1) if "paths" in c else DEFAULT_PATHS
            out["exclude"] = reasoned(c.get("exclude", []), w + ".exclude", "glob")
        if name == "controls":
            if "paths" in c:
                out["paths"] = str_list(c["paths"], w + ".paths", 1)
                for g in out["paths"]:
                    if FILE_GLOB.search(g): err(f"{w}.paths: '{g}' names a file pattern; paths are directory globs, not file patterns (use src/**; the check picks the extensions, and a file glob would skip .jsx)")
            elif mode == "enforce": err(f"{w}.paths is required when mode is 'enforce' (directory globs such as src/**; there is no default)")
            out["exclude"] = reasoned(c.get("exclude", []), w + ".exclude", "glob")
            rep = c.get("replacements", {})
            if not isinstance(rep, dict) or not all(isinstance(k, str) and re.fullmatch(r"[a-z][a-z0-9]*", k) and nonempty_str(v) for k, v in rep.items()):
                err(f"{w}.replacements must be an object of lower-case tag name -> non-empty text")
            else: out["replacements"] = dict(rep)
        if name == "dberrors":
            if "paths" in c:
                out["paths"] = str_list(c["paths"], w + ".paths", 1)
                for g in out["paths"]:
                    if FILE_GLOB.search(g): err(f"{w}.paths: '{g}' names a file pattern; paths are directory globs, not file patterns (use src/**; the check picks the extensions)")
            elif mode == "enforce": err(f"{w}.paths is required when mode is 'enforce' (directory globs such as src/**; there is no default)")
            if "projects" in c: out["projects"] = str_list(c["projects"], w + ".projects", 1)
            elif mode == "enforce": err(f"{w}.projects is required when mode is 'enforce' (the tsconfig files the check builds its programs from; a solution file with references is followed)")
            out["exclude"] = reasoned(c.get("exclude", []), w + ".exclude", "glob")
            out["handlers"] = str_list(c.get("handlers", []), w + ".handlers")
            out["notifiers"] = reasoned(c.get("notifiers", []), w + ".notifiers", "name")
            r = c.get("root", ".")
            if not nonempty_str(r) or r.startswith(("-", "/")) or r != os.path.normpath(r) or ".." in r.split("/") or not re.fullmatch(r"[A-Za-z0-9._/-]+", r):
                err(f"{w}.root must be a plain folder path inside the repo (default '.'; no leading '-' or '/', no '..', no trailing '/')")
            else: out["root"] = r
        if name == "access":
            if "schemas" in c:
                out["schemas"] = str_list(c["schemas"], w + ".schemas", 1)
                for x in out["schemas"]:
                    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", x): err(f"{w}.schemas: '{x}' is not a plain schema name (letters, digits, underscore)")
            elif mode == "enforce": err(f"{w}.schemas is required when mode is 'enforce' (the exposed schemas; the branch's supabase/config.toml is not read, so a branch cannot narrow what is checked)")
            m = c.get("migrations", "supabase/migrations")
            if not nonempty_str(m) or m.startswith(("-", "/")) or ".." in m.split("/") or not re.fullmatch(r"[A-Za-z0-9._/-]+", m):
                err(f"{w}.migrations must be a path inside the repo (default supabase/migrations; no leading '-' or '/', no '..')")
            else: out["migrations"] = m
            if "twice_from" in c:
                t = c["twice_from"]
                if not nonempty_str(t) or not re.fullmatch(r"[A-Za-z0-9._-]+", t): err(f"{w}.twice_from must be a file-name prefix such as '20261214' (migrations from there on are applied twice)")
                else: out["twice_from"] = t
            known = []
            if not isinstance(c.get("known", []), list): err(f"{w}.known must be a list")
            else:
                for i, e in enumerate(c.get("known", [])):
                    if not isinstance(e, dict) or set(e) - {"rule", "object", "reason"}:
                        err(f"{w}.known[{i}] must be an object with only 'rule', 'object' and 'reason'"); continue
                    if e.get("rule") not in {"1", "2", "3", "4", "5", "6", "7", "8"}:
                        err(f"{w}.known[{i}].rule must be the string '1' to '8' (rule 9 cannot be listed)"); continue
                    if not nonempty_str(e.get("object")) or not nonempty_str(e.get("reason")):
                        err(f"{w}.known[{i}] needs a non-empty 'object' (the key the check prints) and a non-empty 'reason'"); continue
                    known.append({"rule": e["rule"], "object": e["object"], "reason": e["reason"]})
            out["known"] = known
        if name == "build":
            out["commands"] = str_list(c.get("commands", []), w + ".commands", 1) if mode == "enforce" or "commands" in c else []
            out["projects"] = str_list(c.get("projects", []), w + ".projects")
            out["not_projects"] = reasoned(c.get("not_projects", []), w + ".not_projects", "path")
            for t in ("node", "bun"):
                if t in c and not nonempty_str(c[t]): err(f"{w}.{t} must be a non-empty string")
                elif t in c: out[t] = c[t]
            if "tests" in c:
                t = c["tests"]
                if not isinstance(t, dict) or set(t) - {"runner", "reason", "config"}:
                    err(f"{w}.tests must be an object with only 'runner', 'reason' and 'config'")
                elif not nonempty_str(t.get("runner")): err(f"{w}.tests.runner must be a non-empty string ('vitest', or 'none' with a reason)")
                elif t["runner"] == "none" and not nonempty_str(t.get("reason")): err(f"{w}.tests: runner 'none' needs a non-empty 'reason'")
                elif "reason" in t and not nonempty_str(t["reason"]): err(f"{w}.tests.reason must be non-empty if given")
                elif "config" in t and (not nonempty_str(t["config"]) or t["config"].startswith("-") or t["config"].startswith("/") or ".." in t["config"].split("/")):
                    err(f"{w}.tests.config must be a path inside the repo (no leading '-' or '/', no '..')")
                else: out["tests"] = {k: t[k] for k in ("runner", "reason", "config") if k in t}
        res[name] = out
    return res

def block(res, sha):
    """The short list REVIEW.md points at, generated from the effective settings so it cannot drift from them."""
    code = lambda x: "`" + str(x).replace("`", "'") + "`"
    out = [f"**Already enforced by the gate** (generated from platform.config.json{' at ' + code(sha) if sha else ''}; reviewers: do not spend findings on these):"]
    sec, des, bld, ctl, dbe, rul, acc = res["secrets"], res["destructive"], res["build"], res["controls"], res["dberrors"], res["rules"], res["access"]
    out.append("- Secrets (C1): gitleaks over the full history, platform rules" + (f", {len(sec['allow'])} allowlist entr{'y' if len(sec['allow']) == 1 else 'ies'}" if sec["mode"] == "enforce" else "") if sec["mode"] == "enforce"
               else f"- Secrets (C1): OFF, reason: {sec['reason']}")
    if des["mode"] == "enforce":
        out.append("- Destructive operations (C2): current content of files matching " + ", ".join(code(x) for x in des["paths"])
                   + ("; excluded: " + ", ".join(code(e["glob"]) for e in des["exclude"]) if des["exclude"] else ""))
    else: out.append(f"- Destructive operations (C2): OFF, reason: {des['reason']}")
    if bld["mode"] == "enforce":
        out.append("- Typecheck, tests and build (C5): projects " + ", ".join(code(x) for x in bld["projects"]) + "; commands in order: " + ", ".join(code(x) for x in bld["commands"]))
    else: out.append(f"- Typecheck, tests and build (C5): OFF, reason: {bld['reason']}")
    if ctl["mode"] == "enforce":
        out.append("- Controls come from the component library (C7): hand-built controls in " + ", ".join(code(x) for x in ctl["paths"])
                   + ("; excluded: " + ", ".join(code(e["glob"]) for e in ctl["exclude"]) if ctl["exclude"] else ""))
    else: out.append(f"- Controls come from the component library (C7): OFF, reason: {ctl['reason']}")
    if dbe["mode"] == "enforce":
        out.append("- Database errors may not be ignored (C6): a Supabase result whose `error` is not handled, in " + ", ".join(code(x) for x in dbe["paths"])
                   + ("; excluded: " + ", ".join(code(e["glob"]) for e in dbe["exclude"]) if dbe["exclude"] else ""))
    else: out.append(f"- Database errors may not be ignored (C6): OFF, reason: {dbe['reason']}")
    if rul["mode"] == "enforce": out.append("- Rules (C8): `.claude/rules/platform/` equals the platform's `templates/rules` at the pinned commit (committed files, whole set)")
    else: out.append(f"- Rules (C8): OFF, reason: {rul['reason']}")
    if acc["mode"] == "enforce":
        out.append("- Database access (C3): the migrations in " + code(acc["migrations"]) + " applied to a throwaway Postgres, then RLS, grants, policies, SECURITY DEFINER functions, views and public buckets judged from the catalog"
                   + (f"; {len(acc['known'])} known case(s) listed" if acc["known"] else ""))
    else: out.append(f"- Database access (C3): OFF, reason: {acc['reason']}")
    return "\n".join(out)

def main():
    a = sys.argv[1:]
    if not a: print("usage: validate-config.py <repo-dir> [--check NAME --json]", file=sys.stderr); return 2
    repo, want, as_json = a[0], None, "--json" in a
    if "--check" in a: want = a[a.index("--check") + 1] if a.index("--check") + 1 < len(a) else None
    cfg = load(repo)
    res = effective(cfg) if cfg is not None else {}
    if errors:
        print("COULD NOT CHECK: platform.config.json is invalid:", file=sys.stderr)
        for e in errors: print("  - " + e, file=sys.stderr)
        print("  fix: see docs/gate.md for the config format", file=sys.stderr)
        return 2
    if want:
        if want not in res: print(f"COULD NOT CHECK: unknown check {want}", file=sys.stderr); return 2
        print(json.dumps(res[want]) if as_json else json.dumps(res[want], indent=1)); return 0
    if "--all-json" in a:
        sp = cfg.get("summary_paths", []) if isinstance(cfg, dict) else []
        print(json.dumps({"checks": res, "summary_paths": sp}, sort_keys=True)); return 0
    if "--github-output" in a:
        for name in CHECKS: print(f"run_{name}={'true' if res[name]['mode'] == 'enforce' else 'false'}")
        return 0
    if "--block" in a:
        i = a.index("--policy-sha") + 1 if "--policy-sha" in a else None
        print(block(res, a[i] if i is not None and i < len(a) else None)); return 0
    for name in CHECKS:
        print(f"run.{name}={'true' if res[name]['mode'] == 'enforce' else 'false'}")
    for name in CHECKS: print(f"effective.{name}=" + json.dumps(res[name], sort_keys=True))
    return 0

sys.exit(main())
