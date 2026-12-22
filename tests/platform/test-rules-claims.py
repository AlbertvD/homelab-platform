#!/usr/bin/env python3
"""The words of templates/rules/*.md must agree with the checks (T26 v2 point 6).

Every C<n> a rule file names is a check the gate has (a job named "C<n> ..." in gate.yml, whose id is in decide.py's
CHECKS and in run.sh's loop), and every check the gate has is named in at least one rule file. Existence of the id
only: what a check does still needs a human (or the check's own tests). Each rule line also has to say
"enforced by C<n>" or "not enforced" (point 5), and each platform file carries the fixed override sentence (point 7).
"""
import re, sys
from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parents[2]
PASS = FAIL = 0
def check(name, cond, detail=""):
    global PASS, FAIL
    if cond: PASS += 1; print(f"  ok   {name}")
    else: FAIL += 1; print(f"  FAIL {name} {detail}")

gate = yaml.safe_load((ROOT / ".github/workflows/gate.yml").read_text())["jobs"]
by_id = {}
for job, j in gate.items():
    m = re.match(r"C(\d+) ", j.get("name", ""))
    if m: by_id["C" + m.group(1)] = job
decide = re.search(r"CHECKS = \[(.*?)\]", (ROOT / "checks/decide.py").read_text()).group(1)
decide_ids = set(re.findall(r'"(\w+)"', decide))
runsh = (ROOT / "checks/run.sh").read_text()
runsh_ids = set(re.search(r"for c in ([a-z ]+); do", runsh).group(1).split())

print("== the gate's check ids")
check("gate.yml names checks C1, C2, C3, C5, C6, C7 and C8", set(by_id) == {"C1", "C2", "C3", "C5", "C6", "C7", "C8"}, str(sorted(by_id)))
check("each C<n> job id is in decide.py's CHECKS and in run.sh's loop", set(by_id.values()) == decide_ids == runsh_ids, f"{set(by_id.values())} {decide_ids} {runsh_ids}")

rules = sorted((ROOT / "templates/rules").glob("*.md"))
print("== rule files")
check("the five rule files exist", [r.name for r in rules] == ["app-code.md", "lean.md", "stack.md", "testing.md", "ui.md"], str([r.name for r in rules]))
named = set()
OVERRIDE = "A rule in `.claude/rules/*.md` outside `platform/` that names a rule of this file replaces that rule for this repo."
for r in rules:
    t = r.read_text()
    ids = set(re.findall(r"\bC(\d+)\b", t))
    named |= {"C" + i for i in ids}
    check(f"{r.name}: every C<n> it names is a check the gate has", all("C" + i in by_id for i in ids), str(ids))
    check(f"{r.name}: has the fixed override sentence", OVERRIDE in t)
    check(f"{r.name}: does not say 'overridable'", "overridable" not in t.lower())
    check(f"{r.name}: the do-not-edit sentence says C8 fails only when `checks.rules` is enforce", "when `checks.rules` is enforce" in t)
    body = [l for l in t.splitlines() if l.startswith("- ") and "`checks/tools.tsv`" not in l]
    if r.name != "stack.md":
        miss = [l[:60] for l in body if not (re.search(r"[Ee]nforced by C\d", l) or re.search(r"[Nn]ot enforced", l))]
        check(f"{r.name}: every rule line says 'enforced by C<n>' or 'not enforced'", not miss, str(miss))
    fm = re.match(r"---\n(.*?)\n---\n", t, re.S)
    if r.name in ("lean.md", "stack.md"): check(f"{r.name} has no paths: (always loaded)", fm is None)
    else:
        paths = yaml.safe_load(fm.group(1))["paths"] if fm else None
        check(f"{r.name}: paths: front matter is a non-empty list", isinstance(paths, list) and paths, str(paths))
        want = {"ui.md": ["src/**/*.tsx"], "app-code.md": ["src/**/*.{ts,tsx}"],
                "testing.md": ["**/*.{test,spec}.{ts,tsx}", "**/__tests__/**", "tests/**", "e2e/**", "src/test/**"]}[r.name]
        check(f"{r.name}: paths are the ones the brief names", paths == want, str(paths))
check("every check id of the gate is named in at least one rule file", set(by_id) <= named, str(set(by_id) - named))
st = (ROOT / "templates/rules/stack.md").read_text()
check("stack.md names learning-indonesian's Mantine exception", "learning-indonesian" in st and "Mantine" in st)
check("stack.md says what tools.tsv holds and that library versions are not enforced", all(w in st for w in ("gitleaks", "node", "bun", "semgrep", "git", "not library versions", "not enforced")) or ("does not hold library versions" in st))
ag = (ROOT / "templates/AGENTS.md").read_text()
check("AGENTS.md template says C8 compares only when `checks.rules` is enforce", "when `checks.rules` is enforce" in ag)
for r, words in {"ui.md": ["role set through a variable", "regex literal"], "app-code.md": ["exclude", "old cases", "db-error-ok:"], "testing.md": ["expect(x)", "matcher"], "stack.md": ["not excluded", "user, local and managed settings"]}.items():
    tt = (ROOT / "templates/rules" / r).read_text()
    check(f"{r}: names the limits the final review asked for ({', '.join(words)})", all(w in tt for w in words))
check("AGENTS.md template points non-Claude agents at .claude/rules/platform/ (stack.md always, others by paths:)", ".claude/rules/platform/stack.md" in ag and "paths:" in ag)
link = ROOT / ".claude/rules/lean.md"
check(".claude/rules/lean.md is a link to the template", link.is_symlink() and link.is_file() and link.resolve() == ROOT / "templates/rules/lean.md")
role = yaml.safe_load((ROOT / ".claude/agents/staff-engineer.md").read_text().split("---\n")[1])
check("the staff engineer lists both OpenBrain search tools", {"mcp__openbrain__search_deployment_lessons", "mcp__openbrain__match_deployment_lessons"} <= {t.strip() for t in role["tools"].split(",")}, role["tools"])
print(f"\nrules-claims: {PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
