#!/usr/bin/env python3
"""The gate's decision: green only when every expected check ran and passed.

  decide.py <needs.json>      a file holding toJSON(needs)
  decide.py -                 the same on stdin
  decide.py                   the same in the environment variable NEEDS_JSON

Input is the `needs` context of the gate job: job id -> {"result": ..., "outputs": {...}}.
Exit 0 = pass, 1 = the gate must fail, 2 = could not decide (bad input). 1 and 2 both block.

What it requires (nothing is read from the checked-out repository, and nothing from a check job's outputs):
  - needs.config.result is exactly "success" (the config job validated the policy config), and
  - needs.config.outputs.run_<check> is exactly the string "true" or "false" for each of secrets,
    destructive, build, controls, dberrors, rules and access (an empty, missing, differently-cased or non-string value fails: otherwise a broken
    config job would leave no check expected and the gate green with zero checks), and
  - for every check with run_<check> == "true": its job is present in needs and its result is exactly
    "success" (failure, cancelled, skipped, empty or anything else fails; a job timeout arrives as failure or
    cancelled), and
  - for every check with "false": its job is absent, skipped or success (a job that was not expected but
    failed or was cancelled is odd, so it fails).
"""
import json, os, sys

CHECKS = ["secrets", "destructive", "build", "controls", "dberrors", "rules", "access"]   # job ids, equal to the check names
problems = []

def no_dups(pairs):
    d = {}
    for k, v in pairs:
        if k in d: raise ValueError(f"duplicate key '{k}'")
        d[k] = v
    return d

def load():
    a = sys.argv[1:]
    try:
        if a and a[0] == "-": raw = sys.stdin.read()
        elif a: raw = open(a[0], encoding="utf-8").read()
        else: raw = os.environ.get("NEEDS_JSON", "")
        data = json.loads(raw, object_pairs_hook=no_dups)
    except (ValueError, OSError) as e:
        print(f"COULD NOT DECIDE: the needs JSON is not usable: {e} (not valid JSON, or a duplicate key)", file=sys.stderr); sys.exit(2)
    if not isinstance(data, dict):
        print("COULD NOT DECIDE: the needs JSON must be an object of job id -> {result, outputs}", file=sys.stderr); sys.exit(2)
    return data

def result_of(needs, job):
    j = needs.get(job)
    if not isinstance(j, dict): return None
    r = j.get("result")
    return r if isinstance(r, str) else ""

def main():
    needs = load()
    cfg = needs.get("config")
    cres = result_of(needs, "config")
    if cres != "success":
        problems.append(f"config job: result is {cres!r}, not 'success' (absent from needs: {cres is None}); the policy config was not validated")
    outputs = cfg.get("outputs") if isinstance(cfg, dict) else None
    if not isinstance(outputs, dict):
        problems.append("config job: no 'outputs' object in needs.config")
        outputs = {}
    expected = {}
    for c in CHECKS:
        v = outputs.get(f"run_{c}", None)
        if v == "true": expected[c] = True
        elif v == "false": expected[c] = False
        else: problems.append(f"config output run_{c} is {v!r}: must be exactly the string 'true' or 'false' (key missing, empty or wrong)")
    rows = []
    for c in CHECKS:
        res = result_of(needs, c)
        shown = "absent" if res is None else (res or "(empty)")
        want = expected.get(c)
        if want is True:
            rows.append((c, "expected", shown))
            if res != "success":
                problems.append(f"check {c}: expected to run but its result is {shown!r}, not 'success'")
        elif want is False:
            rows.append((c, "off", shown))
            if res not in (None, "skipped", "success"):
                problems.append(f"check {c}: switched off by the config but its job result is {shown!r}")
        else:
            rows.append((c, "unknown", shown))
    print("gate decision:")
    print(f"  {'check':<12}{'config says':<14}job result")
    for c, w, r in rows: print(f"  {c:<12}{w:<14}{r}")
    n_run = sum(1 for v in expected.values() if v)
    if problems:
        print(f"FAIL: the gate is red ({len(problems)} problem(s)):", file=sys.stderr)
        for p in problems: print("  - " + p, file=sys.stderr)
        print("  fix: open the failed or missing check job above; for a config problem see docs/gate.md", file=sys.stderr)
        return 1
    note = "" if n_run else " WARNING: the config switched every check off, 0 checks ran"
    print(f"PASS: {n_run} of {len(CHECKS)} checks expected, ran and passed;{note}" if note else f"PASS: all {n_run} expected checks ran and passed")
    return 0

sys.exit(main())
