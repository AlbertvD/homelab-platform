#!/usr/bin/env python3
"""Self-tests for .github/workflows/safety.yml without GitHub: the job's shape, and its own step texts run as bash
in throwaway repos, one case per way the job can be green or red. The pinned gitleaks is downloaded once.
`run_job` stands in for GitHub: which steps run follows the `if:` lines asserted under "shape".
Needs PyYAML."""
import os, re, secrets, shutil, string, subprocess, sys, tempfile
from pathlib import Path

try: import yaml
except ImportError: sys.exit("FAIL: needs PyYAML (python3 -m pip install pyyaml)")

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github" / "workflows"
PASS = FAIL = 0
def check(n, cond, why=""):
    global PASS, FAIL
    if cond: PASS += 1; print(f"  ok   {n}")
    else: FAIL += 1; print(f"  FAIL {n}" + (f" ({why})" if why else ""))
def sq(v): return re.sub(r"\s+", "", str(v or ""))

text = (WORKFLOWS / "safety.yml").read_text()
wf = yaml.safe_load(text)
on = wf.get(True, wf.get("on"))["workflow_call"]   # PyYAML reads the key `on` as True
jobs = wf["jobs"]
job = jobs.get("checks", {})
steps = job.get("steps", [])
by_id = {s["id"]: s for s in steps if "id" in s}
CHECKS = ["destructive", "compose", "secrets"]
RAN = "!cancelled() && steps.platform.outcome == 'success'"

print("== shape")
check("callers' inputs are unchanged", sorted(on["inputs"]) == ["run_compose_validate", "runner"] and on["inputs"]["run_compose_validate"]["default"] is False and on["inputs"]["runner"]["default"] == "ubuntu-latest")
check("both secrets stay declared, neither required", {k: v["required"] for k, v in on["secrets"].items()} == {"PLATFORM_TOKEN": False, "SEMGREP_APP_TOKEN": False})
check("PLATFORM_TOKEN is never read", "secrets.PLATFORM_TOKEN" not in text)
check("two jobs: checks and semgrep", list(jobs) == ["checks", "semgrep"], str(list(jobs)))
check("the job has a time limit, the runner fallback and no needs or if", job.get("timeout-minutes") == 10 and sq(job.get("runs-on")) == "${{inputs.runner||'ubuntu-latest'}}" and not {"needs", "if", "continue-on-error"} & set(job))
ids = [s.get("id") for s in steps]
check("order: value check, app, platform, the three checks, result", ids == ["own", "app", "platform", *CHECKS, "result"], str(ids))
if ids == ["own", "app", "platform", *CHECKS, "result"]:
    app, plat = by_id["app"]["with"], by_id["platform"]["with"]
    check("the caller: full history, no token left behind", app == {"fetch-depth": 0, "persist-credentials": False}, str(app))
    check("the platform: own commit, .platform, no token, no status condition", sq(plat["ref"]) == "${{job.workflow_sha}}" and plat["path"] == ".platform" and "token" not in plat and plat["persist-credentials"] is False and "if" not in by_id["platform"])
    check("every check runs after a red one, never without the platform's files", all(by_id[i].get("continue-on-error") is True for i in CHECKS) and by_id["destructive"]["if"] == by_id["secrets"]["if"] == "${{ " + RAN + " }}")
    check("compose only when asked", by_id["compose"]["if"] == "${{ " + RAN + " && inputs.run_compose_validate }}")
    check("no other step may fail quietly", [s.get("id") for s in steps if s.get("continue-on-error")] == CHECKS)
    check("the result step always runs and is last", sq(by_id["result"]["if"]) == "${{always()}}")
check("no ${{ inside any run:", not [s["run"] for s in steps if "${{" in s.get("run", "")])
ci = (WORKFLOWS / "platform-ci.yml").read_text()
check("gitleaks.yml is gone and platform CI scans with checks/secrets.sh", not (WORKFLOWS / "gitleaks.yml").exists() and "gitleaks.yml" not in ci and "bash checks/secrets.sh ." in ci and "fetch-depth: 0" in ci)
scan = [s for s in yaml.safe_load(ci)["jobs"]["self-tests"]["steps"] if s.get("name") == "Secret scan"]
check("platform CI's secret scan also runs after red tests", len(scan) == 1 and sq(scan[0].get("if")) == "${{!cancelled()}}")
if FAIL:
    print(f"\nsafety-workflow: {PASS} passed, {FAIL} failed"); sys.exit(1)

tmp = Path(tempfile.mkdtemp(prefix="safety."))
BASE_ENV = {"PATH": os.environ["PATH"], "HOME": str(tmp), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}

def step_env(step, event, before, compose):
    values = {"${{github.event_name}}": event, "${{github.event.before}}": before,
              "${{github.event_name=='push'&&github.event.before||''}}": before if event == "push" else "",
              "${{inputs.run_compose_validate}}": str(compose).lower()}
    return {k: values[sq(v)] for k, v in step.get("env", {}).items()}

def bash(script, cwd, env):
    p = subprocess.run(["bash", "--noprofile", "--norc", "-e", "-c", script], cwd=cwd, env=env, capture_output=True, text=True, timeout=300)
    return p.returncode, p.stdout + p.stderr

def result(outcomes, compose):
    """Run the result step on these outcomes. Returns (exit code, summary)."""
    step = by_id["result"]; summary = tmp / "summary"; summary.write_text("")
    env = {}
    for k, v in step["env"].items():
        m = re.fullmatch(r"\$\{\{steps\.(\w+)\.outcome\}\}", sq(v))
        env[k] = outcomes[m.group(1)] if m else step_env({"env": {k: v}}, "", "", compose)[k]
    rc, _ = bash(step["run"], tmp, {**BASE_ENV, **env, "GITHUB_STEP_SUMMARY": str(summary)})
    return rc, summary.read_text()

def run_job(repo, event, before="", base_ref="main", compose=True, path=None):
    outcomes, out = {}, {}
    for i in CHECKS:
        if i == "compose" and not compose: outcomes[i] = "skipped"; continue
        env = {**BASE_ENV, "RUNNER_TEMP": str(tmp / "runner"), **step_env(by_id[i], event, before, compose)}
        if event == "pull_request": env["GITHUB_BASE_REF"] = base_ref
        if path: env["PATH"] = f"{path}:{env['PATH']}"
        rc, out[i] = bash(by_id[i]["run"], repo, env)
        outcomes[i] = "success" if rc == 0 else "failure"
    rc, summary = result(outcomes, compose)
    return rc, outcomes, summary, out

def git(repo, *args):
    return subprocess.run(["git", "-C", str(repo), *args], env=BASE_ENV, capture_output=True, text=True, check=True).stdout.strip()
def put(repo, name, content):
    (repo / name).parent.mkdir(exist_ok=True); (repo / name).write_text(content + "\n"); git(repo, "add", name); git(repo, "commit", "-qm", name)
    return git(repo, "rev-parse", "HEAD")
def new_repo():
    repo = Path(tempfile.mkdtemp(dir=tmp))
    git(repo, "init", "-q", "-b", "main"); git(repo, "config", "user.email", "t@example.invalid"); git(repo, "config", "user.name", "t")
    (repo / ".platform").symlink_to(ROOT)   # what the second checkout puts there
    put(repo, "README.md", "x")
    return repo
def pull_request(commits):
    """main, a branch with these commits, and GitHub's merge commit checked out. Returns the repo."""
    repo = new_repo()
    git(repo, "update-ref", "refs/remotes/origin/main", "HEAD"); git(repo, "checkout", "-qb", "topic")
    for n, (name, content) in enumerate(commits): put(repo, name, content)
    git(repo, "checkout", "-q", "--detach", "main"); git(repo, "merge", "-q", "--no-ff", "-m", "merge", "topic")
    return repo

TOKEN = "ghp_" + "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(36))
SECRET = ("leak.txt", f"token = {TOKEN}")
BAD_COMPOSE = ("docker-compose.yml", "services:\n  a:\n    image: nginx\n    restart: always\n    no_such_key: true")   # needs docker, as on the runners
DROP = ("a.sql", "DROP " + "TABLE users;")
CLEAN = ("a.txt", "x")
ZERO, GONE = "0" * 40, "f" * 40

def expect(name, got, red=(), has=""):
    rc, outcomes, summary, out = got
    failed = sorted(i for i in CHECKS if outcomes[i] == "failure")
    detail = f"rc {rc} {outcomes} " + "".join(out.get(i, "")[-300:] for i in failed or CHECKS)
    check(name, failed == sorted(red) and (rc != 0) == bool(red) and has in summary, detail)

print("== each check red on its own, and two at once")
expect("a clean PR is green and names all three", run_job(pull_request([CLEAN]), "pull_request"), has="Destructive operations: passed\n- Compose files: passed\n- Secrets: passed")
expect("destructive alone", run_job(pull_request([DROP]), "pull_request"), ["destructive"], "Destructive operations: FAILED")
expect("compose alone", run_job(pull_request([BAD_COMPOSE]), "pull_request"), ["compose"], "Compose files: FAILED")
expect("a secret alone", run_job(pull_request([SECRET]), "pull_request"), ["secrets"], "Secrets: FAILED")
expect("two red at once, the third still ran", run_job(pull_request([DROP, SECRET]), "pull_request"), ["destructive", "secrets"], "Compose files: passed")
expect("a caller without compose: not asked, green", run_job(pull_request([BAD_COMPOSE]), "pull_request", compose=False), has="Compose files: not asked")

print("== a check that cannot run is red")
expect("compose: the PR's base branch is not there", run_job(pull_request([CLEAN]), "pull_request", base_ref="gone"), ["compose"])
repo = new_repo(); git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
expect("secrets and destructive: no first parent (gitleaks itself exits 0 here)", run_job(repo, "pull_request"), ["destructive", "secrets"])
repo = new_repo(); put(repo, *CLEAN)
(repo / ".platform").unlink()
expect("the platform's files are missing: every check is red", run_job(repo, "schedule"), CHECKS)
good = {"destructive": "success", "compose": "success", "secrets": "success"}
for check_id in CHECKS:
    for outcome in ["skipped", "cancelled", ""]:
        rc, summary = result({**good, check_id: outcome}, True)
        check(f"result: {check_id} {outcome or '(empty)'} is red and named DID NOT RUN", rc != 0 and summary.count("DID NOT RUN") == 1, summary)
rc, summary = result({**good, "compose": "skipped"}, False)
check("result: compose skipped and not asked is green", rc == 0, summary)

print("== secrets: git dies under gitleaks, which then exits 0")
def bad_git(when, how):
    """A folder for PATH with a `git` that does `how` when its arguments match the case pattern `when`."""
    d = Path(tempfile.mkdtemp(dir=tmp))
    (d / "git").write_text(f'#!/bin/bash\ncase " $* " in {when}) {how};; esac\nexec {shutil.which("git")} "$@"\n'); (d / "git").chmod(0o755)
    return d
LOG, ITS_LOG = '*" log "*', '*" -C "*" log "*'   # gitleaks starts `git -C <repo> log`
leak = pull_request([SECRET])
for name, when, how in [("kills itself on log", LOG, "kill -9 $$"), ("exits 128 silently on log", LOG, "exit 128"),
                        ("gitleaks' own git is killed", ITS_LOG, "kill -9 $$"), ("gitleaks' own git exits 128 silently", ITS_LOG, "exit 128")]:
    expect(name, run_job(leak, "pull_request", compose=False, path=bad_git(when, how)), ["secrets"])
expect("only the count's git fails, on a clean PR", run_job(pull_request([CLEAN]), "pull_request", compose=False, path=bad_git('*" --format=@@@%H "*', "exit 128")), ["secrets"])
repo = new_repo(); put(repo, *CLEAN)
expect("schedule: gitleaks' own git is killed", run_job(repo, "schedule", compose=False, path=bad_git(ITS_LOG, "kill -9 $$")), ["secrets"])
# git dies after the newest commit: gitleaks has read one of the three, not none, and the secret is in the oldest
real_git = shutil.which("git")
half = run_job(pull_request([SECRET, CLEAN, ("b.txt", "y")]), "pull_request", compose=False, path=bad_git(ITS_LOG, f'{real_git} "$@" | head -n 28; kill -9 $$'))
expect("gitleaks' own git is killed halfway", half, ["secrets"])
check("  ...and it had read some commits, not none", re.search(r"gitleaks scanned .[12]. commits, git has 3 ", half[3]["secrets"]), half[3]["secrets"][-300:])
# nothing to count (the push only deletes) and git complains: only the rule on gitleaks' ERR lines is left to see it
repo = new_repo(); old = git(repo, "rev-parse", "HEAD"); git(repo, "rm", "-q", "README.md"); git(repo, "commit", "-qm", "delete")
noisy = run_job(repo, "push", before=old, compose=False, path=bad_git(ITS_LOG, "echo 'error: something is wrong' >&2"))
expect("gitleaks' own git complains and the counts agree", noisy, ["secrets"])
repo = new_repo(); (repo / "bin").write_bytes(b"\0\1"); git(repo, "add", "bin"); git(repo, "commit", "-qm", "binary"); git(repo, "mv", "README.md", "é.md"); git(repo, "commit", "-qm", "rename"); put(repo, "é.txt", "y")
expect("binary, rename and a non-ASCII name: the counts agree", run_job(repo, "schedule", compose=False))

print("== secrets: what each event scans")
repo = pull_request([(f"f{n}.txt", str(n)) for n in range(34)] + [SECRET])
expect("PR of 35 commits, the secret in the last one", run_job(repo, "pull_request"), ["secrets"])
expect("PR: a secret added in the first commit and removed later", run_job(pull_request([SECRET, ("leak.txt", "gone")]), "pull_request"), ["secrets"])

repo = new_repo(); put(repo, *SECRET); old = put(repo, *CLEAN); put(repo, "b.txt", "y")
expect("push: a secret from before this push is not scanned", run_job(repo, "push", before=old))
expect("push: the old tip is gone -> full history", run_job(repo, "push", before=GONE), ["secrets"])
expect("push: a new branch (all zeros) -> full history", run_job(repo, "push", before=ZERO), ["secrets"])
expect("schedule: full history", run_job(repo, "schedule"), ["secrets"])
expect("manual start: full history", run_job(repo, "workflow_dispatch"), ["secrets"])
repo = new_repo(); old = git(repo, "rev-parse", "HEAD"); put(repo, *SECRET); put(repo, "leak.txt", "gone")
expect("push: a secret in an earlier commit of the same push", run_job(repo, "push", before=old), ["secrets"])
log = run_job(repo, "schedule")[3]["secrets"]
check("the log names the file and never the value", "leak.txt" in log and TOKEN not in log, log[-400:])
fingerprint = re.search(r"Fingerprint:\s*(\S+)", log)
if fingerprint:
    put(repo, ".gitleaksignore", fingerprint.group(1))
    expect("the repo's .gitleaksignore is read", run_job(repo, "schedule"))
else:
    check("the log gives the fingerprint", False, log[-400:])
repo = new_repo(); put(repo, "a.txt", SECRET[1] + " # gitleaks:allow")
expect("gitleaks:allow on the line is read", run_job(repo, "schedule"))
repo = new_repo(); put(repo, ".gitleaks.toml", "[allowlist]\npaths = ['''leak\\.txt''']"); put(repo, *SECRET)
expect("the repo's .gitleaks.toml is read", run_job(repo, "schedule"))

print("== compose on a push compares with the push's own base")
repo = new_repo(); old = git(repo, "rev-parse", "HEAD"); put(repo, *BAD_COMPOSE); put(repo, *CLEAN)
expect("a broken file in an earlier commit of the push", run_job(repo, "push", before=old), ["compose"])
expect("a broken file in a folder with a non-ASCII name", run_job(pull_request([("café/" + BAD_COMPOSE[0], BAD_COMPOSE[1])]), "pull_request"), ["compose"])
repo = new_repo(); old = git(repo, "rev-parse", "HEAD"); put(repo, *DROP); put(repo, *CLEAN)
expect("push: DROP in an earlier commit", run_job(repo, "push", before=old), ["destructive"])

print(f"\nsafety-workflow: {PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
