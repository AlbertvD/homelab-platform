#!/usr/bin/env python3
"""Table tests for checks/decide.py with made-up `toJSON(needs)` values. Real GitHub values for a job's
result are success, failure, cancelled and skipped (a timeout shows as failure or cancelled), plus a job
that is missing from `needs` altogether. The odd values below are there to be refused."""
import json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
DECIDE = os.path.join(os.environ.get("CHECKS_UNDER_TEST", os.path.join(HERE, "..", "..", "checks")), "decide.py")
CHECKS = ["secrets", "destructive", "build", "controls", "dberrors", "rules", "access"]

def needs(config="success", outputs=None, results=None, drop_jobs=(), config_present=True):
    """A made-up needs object. outputs: dict of config outputs (default: all three 'true')."""
    outputs = {f"run_{c}": "true" for c in CHECKS} if outputs is None else outputs
    n = {}
    if config_present: n["config"] = {"result": config, "outputs": outputs}
    for c in CHECKS:
        if c in drop_jobs: continue
        n[c] = {"result": (results or {}).get(c, "success"), "outputs": {}}
    n["resolve-platform"] = {"result": "success", "outputs": {"platform_sha": "0" * 40}}
    return n

def run(n, via="arg"):
    raw = n if isinstance(n, str) else json.dumps(n)
    env = {"PATH": os.environ["PATH"], "LANG": "C"}
    if via == "env":
        r = subprocess.run([sys.executable, "-I", DECIDE], input="", capture_output=True, text=True, env=dict(env, NEEDS_JSON=raw))
    elif via == "stdin":
        r = subprocess.run([sys.executable, "-I", DECIDE, "-"], input=raw, capture_output=True, text=True, env=env)
    else:
        p = os.path.join(os.environ.get("TMPDIR", "/tmp"), f"decide-{os.getpid()}.json")
        open(p, "w").write(raw)
        try: r = subprocess.run([sys.executable, "-I", DECIDE, p], capture_output=True, text=True, env=env)
        finally: os.unlink(p)
    return r.returncode, r.stdout + r.stderr

def outs(**kw):
    o = {f"run_{c}": "true" for c in CHECKS}
    for k, v in kw.items(): o[f"run_{k}"] = v
    return o

def without(key):
    o = outs(); del o[key]; return o

CASES = [
    # name, needs, expected exit, text expected in output
    ("all five expected and passed", needs(), 0, "PASS"),
    ("build off (skipped), the others passed", needs(outputs=outs(build="false"), results={"build": "skipped"}), 0, "PASS"),
    ("build off and its job ran green (script printed SKIPPED)", needs(outputs=outs(build="false")), 0, "PASS"),
    ("build off and the job is absent from needs", needs(outputs=outs(build="false"), drop_jobs=("build",)), 0, "PASS"),
    ("controls off (skipped), the others passed", needs(outputs=outs(controls="false"), results={"controls": "skipped"}), 0, "PASS"),
    ("controls off and its job is absent from needs", needs(outputs=outs(controls="false"), drop_jobs=("controls",)), 0, "PASS"),
    ("dberrors off (skipped), the others passed (T23)", needs(outputs=outs(dberrors="false"), results={"dberrors": "skipped"}), 0, "PASS"),
    ("dberrors off and its job is absent from needs (T23)", needs(outputs=outs(dberrors="false"), drop_jobs=("dberrors",)), 0, "PASS"),
    ("rules off (skipped), the others passed (T26)", needs(outputs=outs(rules="false"), results={"rules": "skipped"}), 0, "PASS"),
    ("rules expected but its job failed (T26)", needs(results={"rules": "failure"}), 1, "rules"),
    ("rules expected but its job is absent (T26)", needs(drop_jobs=("rules",)), 1, "rules"),
    ("rules off but its job failed (T26)", needs(outputs=outs(rules="false"), results={"rules": "failure"}), 1, "rules"),
    ("run_rules missing from the config outputs -> red, not 'off' (T26)", needs(outputs=without("run_rules")), 1, "run_rules"),
    ("all seven off, stated: passes but says no check ran", needs(outputs=outs(secrets="false", destructive="false", build="false", controls="false", dberrors="false", rules="false", access="false"),
        results={"secrets": "skipped", "destructive": "skipped", "build": "skipped", "controls": "skipped", "dberrors": "skipped", "rules": "skipped", "access": "skipped"}), 0, "0 checks"),
    # a check that was expected and did not pass
    *[(f"{c} {res}", needs(results={c: res}), 1, c) for c in CHECKS for res in ("failure", "cancelled", "skipped")],
    *[(f"{c} result empty", needs(results={c: ""}), 1, c) for c in CHECKS],
    *[(f"{c} result 'timed_out' (not a value GitHub sends)", needs(results={c: "timed_out"}), 1, c) for c in CHECKS],
    *[(f"{c} result 'Success' (wrong case)", needs(results={c: "Success"}), 1, c) for c in CHECKS],
    *[(f"{c} expected but its job is absent from needs (m)", needs(drop_jobs=(c,)), 1, c) for c in CHECKS],
    # a check that is switched off must not have run and failed either
    ("build off but its job failed", needs(outputs=outs(build="false"), results={"build": "failure"}), 1, "build"),
    ("controls off but its job failed (F2)", needs(outputs=outs(controls="false"), results={"controls": "failure"}), 1, "controls"),
    ("controls off but its job was cancelled (F2)", needs(outputs=outs(controls="false"), results={"controls": "cancelled"}), 1, "controls"),
    ("run_controls missing from the config outputs -> red, not 'off' (F2)", needs(outputs=without("run_controls")), 1, "run_controls"),
    ("dberrors off but its job failed (T23)", needs(outputs=outs(dberrors="false"), results={"dberrors": "failure"}), 1, "dberrors"),
    ("dberrors off but its job was cancelled (T23)", needs(outputs=outs(dberrors="false"), results={"dberrors": "cancelled"}), 1, "dberrors"),
    ("run_dberrors missing from the config outputs -> red, not 'off' (T23)", needs(outputs=without("run_dberrors")), 1, "run_dberrors"),
    ("build off but its job was cancelled", needs(outputs=outs(build="false"), results={"build": "cancelled"}), 1, "build"),
    # the config job
    ("config job failed", needs(config="failure"), 1, "config"),
    ("config job cancelled", needs(config="cancelled"), 1, "config"),
    ("config job skipped", needs(config="skipped"), 1, "config"),
    ("config result empty", needs(config=""), 1, "config"),
    ("config job absent from needs", needs(config_present=False), 1, "config"),
    # config outputs (6-3)
    ("outputs empty object", needs(outputs={}), 1, "run_secrets"),
    *[(f"outputs key run_{c} missing", needs(outputs=without(f"run_{c}")), 1, f"run_{c}") for c in CHECKS],
    *[(f"run_{c} = 'TRUE'", needs(outputs=outs(**{c: "TRUE"})), 1, f"run_{c}") for c in CHECKS],
    *[(f"run_{c} = 'True'", needs(outputs=outs(**{c: "True"})), 1, f"run_{c}") for c in CHECKS],
    *[(f"run_{c} = '1'", needs(outputs=outs(**{c: "1"})), 1, f"run_{c}") for c in CHECKS],
    *[(f"run_{c} = ''", needs(outputs=outs(**{c: ""})), 1, f"run_{c}") for c in CHECKS],
    *[(f"run_{c} = ' true'", needs(outputs=outs(**{c: " true"})), 1, f"run_{c}") for c in CHECKS],
    *[(f"run_{c} = JSON true (not a string)", needs(outputs=outs(**{c: True})), 1, f"run_{c}") for c in CHECKS],
    *[(f"run_{c} = null", needs(outputs=outs(**{c: None})), 1, f"run_{c}") for c in CHECKS],
    ("config has no outputs key", {**needs(), "config": {"result": "success"}}, 1, "outputs"),
    ("config outputs is a list", {**needs(), "config": {"result": "success", "outputs": []}}, 1, "outputs"),
    # malformed input is 'could not decide'
    ("needs is not JSON", "not json", 2, "JSON"),
    ("needs is a list", [], 2, "object"),
    ("needs is empty", "", 2, "JSON"),
    ("duplicate key in needs", '{"config":{"result":"success","result":"failure","outputs":{}}}', 2, "duplicate"),
]

fails = 0
for name, n, want, text in CASES:
    rc, out = run(n)
    if rc != want or text.lower() not in out.lower():
        fails += 1; print(f"  FAIL {name} (want exit {want} with '{text}', got {rc})"); print("       " + out.strip().replace("\n", "\n       ")[:400])
    else: print(f"  ok   {name}")
for via in ("env", "stdin"):
    rc, out = run(needs(), via); rc2, _ = run(needs(results={"build": "failure"}), via)
    if (rc, rc2) == (0, 1): print(f"  ok   input through {via}")
    else: fails += 1; print(f"  FAIL input through {via} (got {rc}, {rc2})")
rc, out = run(needs(results={"build": "failure"}))
if "secrets" in out and "success" in out and "build" in out: print("  ok   the table lists every check with its result")
else: fails += 1; print("  FAIL the output lacks a per-check table:\n" + out)
print(f"\ndecide: {len(CASES) + 3 - fails} passed, {fails} failed")
sys.exit(1 if fails else 0)
