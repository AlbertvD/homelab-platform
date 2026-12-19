#!/usr/bin/env python3
"""Self-tests for .github/workflows/gate.yml (T11b-2), without GitHub: the workflow's shape, the two shell steps
that run before any platform code exists (runner refusal, tool preflight) executed as the workflow's own text,
the rule "no ${{ in run:", and the check-workflow-versions.py change for the gate job's condition.
Needs PyYAML (like check-workflow-versions.py)."""
import importlib.util, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

try: import yaml
except ImportError: sys.exit("FAIL: needs PyYAML (python3 -m pip install pyyaml)")

ROOT = Path(__file__).resolve().parents[2]
GATE = ROOT / ".github" / "workflows" / "gate.yml"
PASS = FAIL = 0
def ok(n):
    global PASS; PASS += 1; print(f"  ok   {n}")
def bad(n, why=""):
    global FAIL; FAIL += 1; print(f"  FAIL {n}" + (f" ({why})" if why else ""))
def check(n, cond, why=""): ok(n) if cond else bad(n, why)
def sq(v): return re.sub(r"\s+", "", str(v or ""))

if not GATE.exists():
    bad("gate.yml exists"); print(f"\ngate-workflow: {PASS} passed, {FAIL} failed"); sys.exit(1)
text = GATE.read_text()
wf = yaml.safe_load(text)
jobs = wf["jobs"]
on = wf.get(True, wf.get("on"))   # PyYAML reads the key `on` as True
CHECKS = ["secrets", "destructive", "build", "controls", "dberrors", "rules", "access"]

print("== shape")
check("only workflow_call triggers it", list(on) == ["workflow_call"])
inputs = on["workflow_call"].get("inputs", {})
check("one input, runner: a required string with no default", list(inputs) == ["runner"] and inputs["runner"].get("required") is True and inputs["runner"].get("type") == "string" and "default" not in inputs["runner"])
check("no secrets: block (nothing to inherit or pass)", "secrets" not in on["workflow_call"])
check("permissions: contents: read, nothing more", wf.get("permissions") == {"contents": "read"})
check("job ids are exactly the ones decide.py expects, plus resolve-platform, config and gate", set(jobs) == {"resolve-platform", "config", "gate", *CHECKS}, str(sorted(jobs)))
dec = (ROOT / "checks" / "decide.py").read_text()
check("decide.py's CHECKS list is the same seven ids", re.search(r'CHECKS = \["secrets", "destructive", "build", "controls", "dberrors", "rules", "access"\]', dec) is not None)
check("every job runs on ${{ inputs.runner }} and nothing else", all(sq(j.get("runs-on")) == "${{inputs.runner}}" for j in jobs.values()))
check("timeout-minutes on every job (V8-10)", all(isinstance(j.get("timeout-minutes"), int) for j in jobs.values()), str({k: j.get("timeout-minutes") for k, j in jobs.items()}))
check("check timeouts: C1 10, C2 5, C5 20, C7 5, C6 10, C8 5, C3 10", [jobs[c].get("timeout-minutes") for c in CHECKS] == [10, 5, 20, 5, 10, 5, 10])
check("small timeouts on resolve-platform, config and gate", all(jobs[k].get("timeout-minutes", 999) <= 15 for k in ("resolve-platform", "config", "gate")))
check("check jobs declare no outputs", all("outputs" not in jobs[c] for c in CHECKS))
check("no ${{ secrets.", "${{ secrets." not in text and "${{secrets." not in text)
check("no actions/cache (V8-10), and a comment says why", not re.search(r"uses:\s*actions/cache", text) and re.search(r"(?i)no actions/cache", text) is not None)
check("workflow does not use secrets: inherit", "inherit" not in text)

print("== job wiring")
g = jobs["gate"]
check("gate: if is exactly always() && needs.resolve-platform.result == 'success' (V8-5)", sq(g.get("if")) in ("always()&&needs.resolve-platform.result=='success'", "${{always()&&needs.resolve-platform.result=='success'}}"))
need = lambda j: set([jobs[j]["needs"]] if isinstance(jobs[j].get("needs"), str) else jobs[j].get("needs", []))
check("gate needs every other job", need("gate") == {"resolve-platform", "config", *CHECKS})
check("config needs resolve-platform", need("config") == {"resolve-platform"})
for c in CHECKS:
    check(f"{c} needs resolve-platform and config, and runs only when config says true", need(c) == {"resolve-platform", "config"} and sq(jobs[c].get("if")) in (f"needs.config.outputs.run_{c}=='true'", f"${{{{needs.config.outputs.run_{c}=='true'}}}}"), str(jobs[c].get("if")))
outs = jobs["config"].get("outputs", {})
want_outs = {f"run_{c}": f"${{{{steps.decide-set.outputs.run_{c}}}}}" for c in CHECKS}; want_outs["policy_sha"] = "${{steps.decide-set.outputs.policy_sha}}"
check("config outputs map only from step decide-set (V8-2)", {k: sq(v) for k, v in outs.items()} == want_outs, str(outs))
ds = [s for s in jobs["config"]["steps"] if s.get("id") == "decide-set"]
check("exactly one step has id decide-set and it runs gate-config.sh", len(ds) == 1 and "checks/gate-config.sh" in ds[0]["run"])
check("no other config step has an id (outputs cannot come from anywhere else)", [s.get("id") for s in jobs["config"]["steps"] if s.get("id")] == ["decide-set"])

print("== steps")
def runs(job): return [s["run"] for s in jobs[job]["steps"] if "run" in s]
violations = [(j, r.strip().splitlines()[0]) for j in jobs for r in runs(j) if "${{" in r]
check("no ${{ inside any run: (V8-9); expressions go through env:", not violations, str(violations))
check("every uses: is a full 40-hex commit with a version comment", all(re.search(r"uses:\s*\S+@[0-9a-f]{40}\s+#\s*v\S+", l) for l in text.splitlines() if re.search(r"^\s*-?\s*uses:", l)))
checkouts = [s for j in jobs.values() for s in j["steps"] if str(s.get("uses", "")).startswith("actions/checkout@")]
check("every checkout has persist-credentials: false", all(s.get("with", {}).get("persist-credentials") is False for s in checkouts))
app_co = [s for s in checkouts if not s.get("with", {}).get("repository")]
plat_co = [s for s in checkouts if s.get("with", {}).get("repository")]
check("the caller is checked out at app with full history (V8-1, V8-4)", app_co and all(s["with"].get("path") == "app" and s["with"].get("fetch-depth") == 0 for s in app_co))
check("the platform is checked out at platform, at the resolved sha, with no token (V8-1)", plat_co and all(s["with"].get("path") == "platform" and sq(s["with"].get("ref")) == "${{needs.resolve-platform.outputs.platform_sha}}" and "token" not in s["with"] for s in plat_co))
for c in ("config", *CHECKS):
    steps = jobs[c]["steps"]
    check(f"{c}: the first step is the tool preflight", "preflight" in steps[0].get("name", "").lower() and "run" in steps[0])
    first_co = next(i for i, s in enumerate(steps) if str(s.get("uses", "")).startswith("actions/checkout@"))
    check(f"{c}: the preflight comes before any checkout", steps[0].get("name", "").lower().find("preflight") >= 0 and first_co > 0)
check("gate: first step is the tool preflight", "preflight" in jobs["gate"]["steps"][0].get("name", "").lower())
check("resolve-platform: the runner refusal is the first step, before anything is checked out (V8-11)", "runner" in jobs["resolve-platform"]["steps"][0].get("name", "").lower() and "run" in jobs["resolve-platform"]["steps"][0] and not any("checkout" in str(s.get("uses", "")) for s in jobs["resolve-platform"]["steps"]))
pre = [jobs[j]["steps"][0]["run"] for j in ("config", *CHECKS, "gate")]
pre_other = [jobs[j]["steps"][0]["run"] for j in ("config", *[c for c in CHECKS if c != "rules"], "gate")]
check("the preflight text is identical in all the jobs except rules", len(set(pre_other)) == 1)
rp = jobs["rules"]["steps"][0]["run"]
check("rules: its own preflight asks for what C8 and the policy read use (python3 git tar awk sed grep mktemp readlink), not curl or sha256sum", all(t in rp for t in ("python3", "git", "tar", "awk", "sed", "grep", "mktemp", "readlink")) and "curl" not in rp and "sha256sum" not in rp)
for c in CHECKS:
    body = "\n".join(runs(c))
    check(f"{c}: runs gate-run.sh {c} with --event-file, --expect from the config job's policy_sha", f"checks/gate-run.sh {c} app" in body and '--event-file "$GITHUB_EVENT_PATH"' in body and '--expect "$POLICY_SHA"' in body and any(sq(s.get("env", {}).get("POLICY_SHA")) == "${{needs.config.outputs.policy_sha}}" for s in jobs[c]["steps"]))
    check(f"{c}: prints git rev-parse of origin/<default branch> from env (V8-4)", "rev-parse" in body and "origin/$DEFAULT_BRANCH" in body)
check("C6 is its own job (F2): the build job runs nothing of it, and the dberrors job does not need build", "dberrors" not in "\n".join(runs("build")) and "build" not in need("dberrors"))
check("C6 job runs through gate-run.sh dberrors and nothing else from the repo", [r.strip() for r in runs("dberrors")][-1].startswith("bash platform/checks/gate-run.sh dberrors app"))
check("C8 is its own job and runs through gate-run.sh rules, nothing else from the repo; no tool fetch step", [r.strip() for r in runs("rules")][-1].startswith("bash platform/checks/gate-run.sh rules app") and not any("fetch-tool" in r or "install" in r for r in runs("rules")))
cfg_runs = "\n".join(runs("config"))
check("config runs only platform scripts (checks/...), version prints, git reads and echo: no repo code (6-11)", all(re.search(r"^\s*(bash|python3(\s+-I)?|sh|node|bun|npm|make)\s+(\S+)", l) is None or re.search(r"(bash|python3(\s+-I)?)\s+(platform/checks/|--version)", l) for l in cfg_runs.splitlines()) and "app/" not in re.sub(r"git -C app|gate-\w+\.sh app", "", cfg_runs))
check("config's summary step writes to $GITHUB_STEP_SUMMARY via gate-summary.sh --out, nothing else", 'gate-summary.sh app' in cfg_runs and '--out "$GITHUB_STEP_SUMMARY"' in cfg_runs)
gate_body = "\n".join(runs("gate"))
check("gate: decide.py reads needs from env NEEDS_JSON = toJSON(needs)", any(sq(s.get("env", {}).get("NEEDS_JSON")) == "${{toJSON(needs)}}" for s in jobs["gate"]["steps"]) and "checks/decide.py" in gate_body)
check("gate: the decision goes to the step summary and decide's exit code is the step's", "GITHUB_STEP_SUMMARY" in gate_body and re.search(r"exit \"?\$\{?rc", gate_body) is not None)
check("gate: no step has continue-on-error, anywhere", "continue-on-error" not in text)
check("no step has its own if: (a step cannot be skipped into a green job)", all("if" not in s for jb in jobs.values() for s in jb["steps"]))

print("== runner refusal (item 4, V8-11): the workflow's own step, run as bash")
step = jobs["resolve-platform"]["steps"][0]
envname = next((k for k, v in step.get("env", {}).items() if sq(v) == "${{inputs.runner}}"), None)
check("the step reads the label from env, bound to inputs.runner", envname is not None)
def run_step(script, env):
    return subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script], env={"PATH": os.environ["PATH"], **env}, capture_output=True, text=True, timeout=30)
good = ["ubuntu-latest", "ci-plain", "ubuntu-24.04", "macos-14", "windows-latest", "a_b.c-1", "ubuntu-latest-4-cores"]
refused = ["", " ", "self-hosted", "Self-Hosted", "SELF-HOSTED", "master-docker", "Master-Docker", "ci-master-docker", "master-docker-runner", "ci-plain,self-hosted", "[ci-plain]", '["ci-plain"]', "ci-plain self-hosted", " ci-plain", "ci-plain ", "ci-plain\nself-hosted", "a;b", "$(id)", "${{ x }}", "a/b", "-x", "a'b", 'a"b', "::error::x", "ubuntu-latest\r"]
if envname:
    for r in good:
        p = run_step(step["run"], {envname: r}); check(f"label {r!r} is accepted", p.returncode == 0, (p.stdout + p.stderr)[:200])
    for r in refused:
        p = run_step(step["run"], {envname: r}); out = p.stdout + p.stderr
        check(f"label {r!r} is refused (exit 2)", p.returncode == 2, f"rc {p.returncode}")
        check(f"  its message names the runner and has no workflow command except its own ::error::", "runner" in out.lower() and not re.search(r"(?m)^::(?!error::)", out), out[:200])
    p = run_step(step["run"], {envname: "::stop-commands::x"}); check("a label that looks like a workflow command is not echoed at line start", not re.search(r"(?m)^::stop-commands", p.stdout + p.stderr))
    p = run_step(step["run"], {}); check("no variable at all -> refused", p.returncode == 2)

print("== tool preflight (T13 prerequisite): the workflow's own step, run as bash")
pstep = jobs["config"]["steps"][0]["run"]
NEED = ["python3", "git", "curl", "tar", "awk", "sed", "grep", "mktemp", "readlink"]
def path_without(skip):
    d = tempfile.mkdtemp()
    for t in NEED + ["sha256sum", "shasum", "head", "cat", "uname", "env", "dirname", "basename", "tr", "sort", "wc", "printf", "sh", "bash", "date"]:
        if t in skip: continue
        w = shutil.which(t)
        if w: os.symlink(w, os.path.join(d, t))
    return d
d = path_without(set()); p = run_step(pstep, {"PATH": d}); out = p.stdout + p.stderr
check("with every tool present: exit 0 and python3 and git versions printed", p.returncode == 0 and re.search(r"(?i)python.*\d+\.\d+", out) and re.search(r"(?i)git version \d+\.\d+", out), out[:300])
for t in ["python3", "git", "curl", "tar", "awk", "mktemp", "readlink"]:
    d = path_without({t}); p = run_step(pstep, {"PATH": d}); out = p.stdout + p.stderr
    check(f"without {t}: exit 2 and {t} is named", p.returncode == 2 and t in out, f"rc {p.returncode}: {out[:200]}")
d = path_without({"sha256sum", "shasum"}); p = run_step(pstep, {"PATH": d}); check("without sha256sum and shasum: exit 2", p.returncode == 2 and "sha256" in (p.stdout + p.stderr))
d = path_without({"sha256sum"}); p = run_step(pstep, {"PATH": d}); check("shasum alone is enough", p.returncode == 0 or shutil.which("shasum") is None)

print("== check-workflow-versions.py accepts the gate's condition and still refuses others (item 9)")
spec = importlib.util.spec_from_file_location("cwv", ROOT / "tests" / "platform" / "check-workflow-versions.py")
cwv = importlib.util.module_from_spec(spec); spec.loader.exec_module(cwv)
def findings_for(cond):
    base = yaml.safe_load(text); base["jobs"]["gate"]["if"] = cond
    d = Path(tempfile.mkdtemp()); f = d / "gate.yml"; f.write_text(yaml.safe_dump(base)); return list(cwv.check_file(f))
check("gate.yml as written passes the checker", list(cwv.check_file(GATE)) == [], str(list(cwv.check_file(GATE))))
check("always() && needs.resolve-platform.result == 'success' is accepted", findings_for("always() && needs.resolve-platform.result == 'success'") == [])
check("the same with extra grouping and spaces is accepted", findings_for("${{ (always()) && ( needs.resolve-platform.result == 'success' ) }}") == [])
check("the old failure() form is still accepted", findings_for("failure() && needs.resolve-platform.result == 'success'") == [])
for cond in ["always()", "always() && needs.resolve-platform.result == 'failure'", "always() && needs.config.result == 'success'", "!cancelled()", "always() || needs.resolve-platform.result == 'success'", "success() || always()", "always() && needs.resolve-platform.result == 'success' || true"]:
    check(f"refused: {cond}", any(r == "d" for r, _ in findings_for(cond)), "no finding")

print(f"\ngate-workflow: {PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
