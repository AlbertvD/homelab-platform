#!/usr/bin/env python3
"""Build the gitleaks config C1 uses: the platform's rules file plus the allowlist entries of the
POLICY config (checks.secrets.allow, already validated by validate-config.py).

  gl-config.py <platform-rules.toml> <secrets-settings.json>   -> TOML on stdout

Only rule ids and commit ids are written, and both were checked against a strict character set, so
no caller text can add a table or a rule. The entry's 'reason' is not written (gitleaks has no use for it).
"""
import json, re, sys

RULE_ID = re.compile(r"[A-Za-z0-9._-]+")
COMMIT_ID = re.compile(r"[0-9a-f]{40}")

def q(s):  # a TOML basic string; the charset check above means there is nothing to escape
    return json.dumps(s)

def main():
    base = open(sys.argv[1], encoding="utf-8").read()
    allow = json.load(open(sys.argv[2], encoding="utf-8")).get("allow", [])
    out = [base.rstrip("\n"), ""]
    for e in allow:
        if set(e) != {"reason", "rules", "commits"} or not all(RULE_ID.fullmatch(r) for r in e["rules"]) \
                or not all(COMMIT_ID.fullmatch(c) for c in e["commits"]) or not e["rules"] or not e["commits"]:
            print("COULD NOT CHECK: gl-config.py was given an allow entry that validate-config.py should have refused", file=sys.stderr); return 2
        out += ["[[allowlists]]", "targetRules = [" + ", ".join(q(r) for r in e["rules"]) + "]",
                "commits = [" + ", ".join(q(c) for c in e["commits"]) + "]", ""]
    sys.stdout.write("\n".join(out))
    return 0

sys.exit(main())
