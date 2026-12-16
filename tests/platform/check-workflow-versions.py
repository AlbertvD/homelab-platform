#!/usr/bin/env python3
"""A shared workflow must take this repo's files from its own commit.

Fails when a file in .github/workflows/:
  a. looks up the newest commit with ls-remote;
  b. checks out this repo at anything but job.workflow_sha or the output of
     resolve-platform;
  c. calls a workflow of this repo by its full name, which points at another
     version than its own;
  d. uses job.workflow_sha for a checkout without a step that checks the value
     first. That step is run here: it must accept a good value and reject a bad
     sha or repository. If other jobs take the ref from resolve-platform, its
     output must be what that step wrote, each of those jobs must need it
     directly, and neither the job nor the step may continue-on-error. A job
     that sets its own status condition must use one of ACCEPTED_CONDITIONS.

Not covered: other ways to fetch main, such as git clone or curl in a script, a
step that uses an action from this repo, or a checkout that names the repo or
actions/checkout in another way. A pass is not proof that nothing reads main.

Usage: check-workflow-versions.py [repository root]
"""

import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit("FAIL: check-workflow-versions needs PyYAML (python3 -m pip install pyyaml)")

REPO = "AlbertvD/homelab-platform"
OWN_SHA = "${{job.workflow_sha}}"
OWN_REPO = "${{job.workflow_repository}}"
RESOLVED = "${{needs.resolve-platform.outputs.platform_sha}}"

# The only status conditions a job that uses the resolved platform commit may set: both need resolve-platform to have
# succeeded, so an empty ref (which means main) is never used. always() is the gate job's (it must run when a
# check failed or was cancelled, to turn the run red).
ACCEPTED_CONDITIONS = (
    "failure()&&needs.resolve-platform.result=='success'",
    "always()&&needs.resolve-platform.result=='success'",
)
STATUS_FUNCTION = re.compile(r"(success|always|failure|cancelled)\(", re.IGNORECASE)
GOOD_SHA = "0123456789abcdef0123456789abcdef01234567"

# (file, rule): reason. Printed on every run.
EXCEPTIONS = {
    ("openbrain.yml", "b"): "no repo calls this workflow; it still checks out main",
}


def squash(value):
    """An expression without the spaces that do not change its meaning."""
    return re.sub(r"\s+", "", str(value or ""))


def run_check(step, sha, repository=REPO):
    """Run a value check step as GitHub's bash would. Return (passed, outputs)."""
    env = {"PATH": os.environ["PATH"]}
    for name, value in (step.get("env") or {}).items():
        env[name] = {OWN_SHA: sha, OWN_REPO: repository}.get(squash(value), "")
    with tempfile.NamedTemporaryFile() as output:
        env["GITHUB_OUTPUT"] = output.name
        result = subprocess.run(
            ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step["run"]],
            env=env, capture_output=True, timeout=30,
        )
        return result.returncode == 0, Path(output.name).read_text()


def is_value_check(step):
    if "run" not in step or "if" in step or step.get("continue-on-error"):
        return False
    if OWN_SHA not in map(squash, (step.get("env") or {}).values()):
        return False
    bad = [(sha, REPO) for sha in
           ("", "main", GOOD_SHA[:7], GOOD_SHA.upper(), GOOD_SHA + "0")]
    bad += [(GOOD_SHA, repository) for repository in ("", "someone/homelab-platform")]
    return run_check(step, GOOD_SHA)[0] and not any(run_check(step, *case)[0] for case in bad)


def resolver_problem(resolver):
    """Why the output of resolve-platform cannot be trusted as a ref, or None."""
    if resolver.get("continue-on-error"):
        return "resolve-platform has continue-on-error"
    output = squash((resolver.get("outputs") or {}).get("platform_sha"))
    source = re.fullmatch(r"\$\{\{steps\.([\w-]+)\.outputs\.([\w-]+)\}\}", output)
    if not source:
        return f"the output platform_sha is '{output}', not the output of a step"
    step_id, key = source.groups()
    step = next((s for s in resolver.get("steps") or [] if s.get("id") == step_id), {})
    if not is_value_check(step):
        return (f"step '{step_id}', which gives the output, does not pass the value check "
                "(only the step's own env is seen; no if or continue-on-error)")
    written = [line for line in run_check(step, GOOD_SHA)[1].splitlines()
               if line.startswith((f"{key}=", f"{key}<<"))]
    if not written or written[-1] != f"{key}={GOOD_SHA}":
        return f"step '{step_id}' does not write the checked value to '{key}'"
    return None


def has_status_condition(node):
    """True if the job or step condition replaces the default success()."""
    return bool(STATUS_FUNCTION.search(squash(node.get("if"))))


def without_grouping(condition):
    """The condition without ${{ }} and without parentheses that only group."""
    text = re.sub(r"^\$\{\{|\}\}$", "", squash(condition))
    kept, calls = [], []
    for char in text:
        if char == "(":
            calls.append(bool(kept) and kept[-1].isalpha())
            if not calls[-1]:
                continue
        elif char == ")" and calls and not calls.pop():
            continue
        kept.append(char)
    return "".join(kept)


def is_platform_checkout(step):
    if not str(step.get("uses", "")).startswith("actions/checkout@"):
        return False
    repository = squash((step.get("with") or {}).get("repository"))
    return repository.lower() == REPO.lower() or repository == OWN_REPO


def check_file(path):
    """Yield (rule, message) for every breach in one workflow file."""
    jobs = (yaml.safe_load(path.read_text()) or {}).get("jobs") or {}
    resolver = jobs.get("resolve-platform") or {}
    problem = resolver_problem(resolver)

    for job_name, job in jobs.items():
        uses = str(job.get("uses", ""))
        if uses.lower().startswith(f"{REPO}/.github/workflows/".lower()):
            yield "c", f"job {job_name} calls {uses}"

        checked = False
        for step in job.get("steps") or []:
            code = "\n".join(
                line for line in str(step.get("run", "")).splitlines()
                if not line.lstrip().startswith("#")
            )
            if "ls-remote" in code:
                yield "a", f"job {job_name} looks up a commit with ls-remote"
            checked = checked or is_value_check(step)

            if not is_platform_checkout(step):
                continue
            ref = squash((step.get("with") or {}).get("ref"))
            if ref not in (OWN_SHA, RESOLVED):
                yield "b", f"job {job_name} checks out {REPO} at {ref or '(no ref, so main)'}"
            elif ref == OWN_SHA:
                if not checked:
                    yield "d", (f"job {job_name}: no earlier step passes the value check "
                                "(only a step's own env is seen; sha and repository must both be checked)")
                elif has_status_condition(step):
                    yield "d", f"job {job_name} can check out even when the value check failed"
            else:
                needs = job.get("needs") or []
                if "resolve-platform" not in ([needs] if isinstance(needs, str) else needs):
                    yield "d", f"job {job_name} uses the resolved value without needing resolve-platform"
                if problem:
                    yield "d", f"job {job_name} uses the resolved value, but {problem}"
                if has_status_condition(job) and without_grouping(job["if"]) not in ACCEPTED_CONDITIONS:
                    yield "d", (f"job {job_name} has its own status condition; the only accepted ones are "
                                "failure() or always(), each && needs.resolve-platform.result == 'success'")


def main():
    root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]
    files = sorted((root / ".github" / "workflows").glob("*.y*ml"))
    if not files:
        sys.exit(f"FAIL: no workflow files under {root}")

    failures = 0
    for path in files:
        for rule, message in check_file(path):
            reason = EXCEPTIONS.get((path.name, rule))
            if reason:
                print(f"EXCEPTION ({rule}) {path.name}: {message}. Reason: {reason}")
            else:
                print(f"FAIL ({rule}) {path.name}: {message}")
                failures += 1

    if failures:
        sys.exit(f"\nWorkflow version check FAILED: {failures} finding(s).")
    print(f"PASS: {len(files)} workflows: no ls-remote, no call by full name, and each checkout "
          "of this repo by actions/checkout uses a checked own commit, apart from the listed "
          "exceptions. Other ways to fetch main are not covered.")


if __name__ == "__main__":
    main()
