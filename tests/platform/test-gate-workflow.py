#!/usr/bin/env python3
"""Self-tests for .github/workflows/gate.yml (T11b-2), without GitHub: the workflow's shape, the two shell steps
that run before any platform code exists (runner refusal, tool preflight) executed as the workflow's own text,
the rule "no ${{ in run:", and that the three groups are together every check, each once.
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
sys.path.insert(0, str(ROOT / "tests" / "platform" / "lib"))
from gate_table import gate_table
table = gate_table(ROOT)   # [(C-number, check, group)] from checks/gate-run.sh

def validator_checks():
    d = tempfile.mkdtemp()
    Path(d, "platform.config.json").write_text('{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}')
    p = subprocess.run([sys.executable, "-I", str(ROOT / "checks" / "validate-config.py"), d, "--github-output"], capture_output=True, text=True, check=True)
    return [l.split("=")[0][len("run_"):] for l in p.stdout.splitlines()]

print("== shape")
check("only workflow_call triggers it", list(on) == ["workflow_call"])
inputs = on["workflow_call"].get("inputs", {})
check("one input, runner: a required string with no default", list(inputs) == ["runner"] and inputs["runner"].get("required") is True and inputs["runner"].get("type") == "string" and "default" not in inputs["runner"])
check("no secrets: block (nothing to inherit or pass)", "secrets" not in on["workflow_call"])
check("permissions: contents: read, nothing more", wf.get("permissions") == {"contents": "read"})
check("one job", list(jobs) == ["checks"], str(list(jobs)))
job = jobs["checks"]
matrix = job.get("strategy", {}).get("matrix", {})
check("it runs as the three groups, with their time limits", matrix == {"include": [{"group": "small", "minutes": 25}, {"group": "dberrors", "minutes": 10}, {"group": "build", "minutes": 20}]}, str(matrix))
check("fail-fast is false: one red group cancels no other", job.get("strategy", {}).get("fail-fast") is False)
check("timeout-minutes is the group's (V8-10)", sq(job.get("timeout-minutes")) == "${{matrix.minutes}}")
check("no if:, needs: or continue-on-error", not {"if", "needs", "continue-on-error"} & set(job) and all("continue-on-error" not in s for s in job["steps"]))
check("no step has its own if: (a step cannot be skipped into a green job)", all("if" not in s for s in job["steps"]))
check("it runs on ${{ inputs.runner }} and nothing else", sq(job.get("runs-on")) == "${{inputs.runner}}")
check("no outputs", "outputs" not in job)
check("no ${{ secrets.", "${{ secrets." not in text and "${{secrets." not in text)
check("no actions/cache (V8-10), and a comment says why", not re.search(r"uses:\s*actions/cache", text) and re.search(r"(?i)no actions/cache", text) is not None)
check("workflow does not use secrets: inherit", "inherit" not in text)

print("== the groups are every check")
names = [c for _, c, _ in table]
check("together the groups are exactly the validator's checks, each once", sorted(names) == sorted(validator_checks()), f"{names} {validator_checks()}")
check("gate.yml starts exactly the groups of the table", sorted({g for _, _, g in table}) == sorted(i["group"] for i in matrix.get("include", [])))
of = lambda g: [c for _, c, gr in table if gr == g]
check("C5 and C6 share no job, and nothing of theirs is in small", of("build") == ["build"] and of("dberrors") == ["dberrors"] and not {"build", "dberrors"} & set(of("small")), str(table))
check("C3 runs last in small", of("small")[-1:] == ["access"])

print("== steps")
steps = job["steps"]
runs = [s["run"] for s in steps if "run" in s]
violations = [r.strip().splitlines()[0] for r in runs if "${{" in r]
check("no ${{ inside any run: (V8-9); expressions go through env:", not violations, str(violations))
check("every uses: is a full 40-hex commit with a version comment", all(re.search(r"uses:\s*\S+@[0-9a-f]{40}\s+#\s*v\S+", l) for l in text.splitlines() if re.search(r"^\s*-?\s*uses:", l)))
checkouts = [s for s in steps if str(s.get("uses", "")).startswith("actions/checkout@")]
check("two checkouts, with persist-credentials: false", len(checkouts) == 2 and all(s.get("with", {}).get("persist-credentials") is False for s in checkouts))
app_co, plat_co = [s.get("with", {}) for s in checkouts] if len(checkouts) == 2 else ({}, {})
check("the caller is checked out at app with full history (V8-1, V8-4)", not app_co.get("repository") and app_co.get("path") == "app" and app_co.get("fetch-depth") == 0)
check("the platform is checked out at platform, at job.workflow_sha, with no token (V8-1)", plat_co.get("repository") == "AlbertvD/homelab-platform" and plat_co.get("path") == "platform" and sq(plat_co.get("ref")) == "${{job.workflow_sha}}" and "token" not in plat_co)
# a manual start must get the branch's real tip: with a commit, checkout would move origin/<default> back to the run's own
TIP_REF = "${{ github.event_name == 'workflow_dispatch' && format('refs/heads/{0}', github.event.repository.default_branch) || '' }}"
check("the caller's ref: the default branch on a manual start, else the run's own commit", app_co.get("ref") == TIP_REF, str(app_co.get("ref")))
name = lambda i: steps[i].get("name", "").lower()
first_co = next(i for i, s in enumerate(steps) if s in checkouts)
check("the runner refusal is the first step (V8-11)", "runner" in name(0) and "run" in steps[0])
pre = next((i for i, s in enumerate(steps) if "preflight" in name(i)), 99)
check("the tool preflight comes before any checkout", 0 < pre < first_co)
last = steps[-1]
check("the last step runs gate-run.sh for the matrix group, with the event file", last.get("run", "").strip() == 'bash platform/checks/gate-run.sh "$GROUP" app --event-file "$GITHUB_EVENT_PATH"' and sq(last.get("env", {}).get("GROUP")) == "${{matrix.group}}", str(last))
check("the last step has only name, env and run, and no defaults: or env: sits above it (nothing can swallow its exit code)", set(last) == {"name", "env", "run"} and not {"defaults", "env"} & (set(wf) | set(job)), str(sorted(last)))
check("no other step runs a platform script or repo code", not any(re.search(r"platform/|\bapp/|\bbun\b|\bnode\b|\bnpm\b|\bmake\b", r) for r in runs[:-1]))

print("== runner refusal (item 4, V8-11): the workflow's own step, run as bash")
step = steps[0]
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
pstep = next(s["run"] for s in steps if "preflight" in s.get("name", "").lower())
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

print("== docs/gate.md: one check as a step")
doc = (ROOT / "docs" / "gate.md").read_text()
part = doc.split("### One check as a step", 1)[1].split("\n#", 1)[0] if "### One check as a step" in doc else ""
cmd = re.search(r'`bash \.platform/(checks/gate-run\.sh) (\S+) \. --event-file "\$GITHUB_EVENT_PATH"`', part)
check("it gives the command, with a script and a group that exist", bool(cmd) and (ROOT / cmd[1]).is_file() and cmd[2] in {g for _, _, g in table})
check("it asks for the full history, or a pull request's policy cannot be read", "fetch-depth: 0" in part)

print("== check-workflow-versions.py")
spec = importlib.util.spec_from_file_location("cwv", ROOT / "tests" / "platform" / "check-workflow-versions.py")
cwv = importlib.util.module_from_spec(spec); spec.loader.exec_module(cwv)
check("gate.yml as written passes the checker", list(cwv.check_file(GATE)) == [], str(list(cwv.check_file(GATE))))
def findings_for(cond):
    base = yaml.safe_load((ROOT / ".github" / "workflows" / "safety.yml").read_text())
    next(s for s in base["jobs"]["checks"]["steps"] if s.get("id") == "platform")["if"] = cond
    d = Path(tempfile.mkdtemp()); f = d / "safety.yml"; f.write_text(yaml.safe_dump(base)); return list(cwv.check_file(f))
for cond in ["always()", "${{ !cancelled() }}", "failure()"]:
    check(f"a checkout of the resolved commit may set no status condition: {cond}", any(r == "d" for r, _ in findings_for(cond)), "no finding")
with tempfile.TemporaryDirectory() as d:
    f = Path(d) / "w.yml"; f.write_text("jobs: {bare: {runs-on: x}, limited: {runs-on: x, timeout-minutes: 5}, caller: {uses: ./w.yml}}")
    check("only a job with runs-on and no time limit is refused", [m for _, m in cwv.check_file(f)] == ["job bare has no timeout-minutes"])
print(f"\ngate-workflow: {PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
