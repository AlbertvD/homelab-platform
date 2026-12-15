#!/usr/bin/env python3
"""Validate <repo>/platform.config.json. The platform's own copy; never run a caller's.

  validate-config.py <repo-dir>                  print run.<check>=true|false and effective settings
  validate-config.py <repo-dir> --check NAME --json   print that check's settings as JSON
Exit 0 valid, 2 invalid/missing (could not check). Unknown keys anywhere = 2.
"""
import json, os, sys

DEFAULT_PATHS = ["supabase/migrations/**", "**/*.sql", "**/*.sh", "scripts/**", ".github/workflows/**"]
CHECKS = {
    "secrets": {"mode", "reason"},
    "destructive": {"mode", "reason", "paths", "exclude"},
    "build": {"mode", "reason", "commands", "projects", "not_projects", "node", "bun"},
}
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
    for k in set(cfg) - {"version", "checks"}: err(f"unknown top-level key '{k}'")
    if type(cfg.get("version")) is not int or cfg.get("version") != 1: err("'version' must be 1")
    checks = cfg.get("checks")
    if not isinstance(checks, dict): err("'checks' must be an object"); return res
    for k in set(checks) - set(CHECKS): err(f"unknown check '{k}' (known: {', '.join(sorted(CHECKS))})")
    for name, allowed in CHECKS.items():
        c = checks.get(name)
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
        if name == "destructive":
            out["paths"] = str_list(c["paths"], w + ".paths", 1) if "paths" in c else DEFAULT_PATHS
            out["exclude"] = reasoned(c.get("exclude", []), w + ".exclude", "glob")
        if name == "build":
            out["commands"] = str_list(c.get("commands", []), w + ".commands", 1) if mode == "enforce" or "commands" in c else []
            out["projects"] = str_list(c.get("projects", []), w + ".projects")
            out["not_projects"] = reasoned(c.get("not_projects", []), w + ".not_projects", "path")
            for t in ("node", "bun"):
                if t in c and not nonempty_str(c[t]): err(f"{w}.{t} must be a non-empty string")
                elif t in c: out[t] = c[t]
        res[name] = out
    return res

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
    for name in CHECKS:
        print(f"run.{name}={'true' if res[name]['mode'] == 'enforce' else 'false'}")
    for name in CHECKS: print(f"effective.{name}=" + json.dumps(res[name], sort_keys=True))
    return 0

sys.exit(main())
