#!/usr/bin/env python3
"""A shared workflow must take this repo's files from its own commit.

Fails when a file in .github/workflows/:
  a. looks up the newest commit with ls-remote;
  b. checks out this repo at anything but job.workflow_sha or the output of
     resolve-platform;
  c. calls a workflow of this repo by its full name, which points at another
     version than its own;
  d. uses job.workflow_sha for a checkout without a step that checks the value
     first. That step is run here with a good and with bad values. A job or
     step that also runs after failures must not get past a failed check: a job
     using resolve-platform needs RESOLVE_SUCCEEDED as a condition of its own.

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

RESOLVE_SUCCEEDED = "needs.resolve-platform.result=='success'"

# (file, rule): reason. Printed on every run.
EXCEPTIONS = {
    ("openbrain.yml", "b"): "no repo calls this workflow; it still checks out main",
}


def squash(value):
    """An expression without the spaces that do not change its meaning."""
    return re.sub(r"\s+", "", str(value or ""))


def run_check(step, sha, repository=REPO):
    """Run a value check step as GitHub's default bash would. True if it passes."""
    env = {"PATH": os.environ["PATH"]}
    for name, value in (step.get("env") or {}).items():
        env[name] = {OWN_SHA: sha, OWN_REPO: repository}.get(squash(value), "")
    with tempfile.NamedTemporaryFile() as output:
        env["GITHUB_OUTPUT"] = output.name
        result = subprocess.run(
            ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step["run"]],
            env=env, capture_output=True, timeout=30,
        )
    return result.returncode == 0


def is_value_check(step):
    if "run" not in step or "if" in step or step.get("continue-on-error"):
        return False
    if OWN_SHA not in map(squash, (step.get("env") or {}).values()):
        return False
    good = "0123456789abcdef0123456789abcdef01234567"
    bad = ["", "main", good[:7], good.upper(), good + "0"]
    return run_check(step, good) and not any(run_check(step, sha) for sha in bad)


def runs_after_failures(node):
    """True if the job or step condition overrides the default success()."""
    return bool(re.search(r"(always|failure|cancelled)\(\)", squash(node.get("if"))))


def requires_resolved(job):
    """True if the job cannot run unless resolve-platform succeeded."""
    condition = re.sub(r"^\$\{\{|\}\}$", "", squash(job.get("if")))
    return "||" not in condition and RESOLVE_SUCCEEDED in condition.split("&&")


def is_platform_checkout(step):
    if not str(step.get("uses", "")).startswith("actions/checkout@"):
        return False
    repository = squash((step.get("with") or {}).get("repository"))
    return repository.lower() == REPO.lower() or repository == OWN_REPO


def check_file(path):
    """Yield (rule, message) for every breach in one workflow file."""
    jobs = (yaml.safe_load(path.read_text()) or {}).get("jobs") or {}
    resolver = jobs.get("resolve-platform") or {}
    resolver_checked = any(is_value_check(s) for s in resolver.get("steps") or [])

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
            elif ref == OWN_SHA and not checked:
                yield "d", f"job {job_name} checks out job.workflow_sha without checking it first"
            elif ref == RESOLVED and not resolver_checked:
                yield "d", f"job {job_name} uses resolve-platform, which does not check the value"
            elif ref == RESOLVED and runs_after_failures(job) and not requires_resolved(job):
                yield "d", f"job {job_name} runs after failures without requiring {RESOLVE_SUCCEEDED}"
            elif ref == OWN_SHA and runs_after_failures(step):
                yield "d", f"job {job_name} checks out even when the value check failed"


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
    print(f"PASS: {len(files)} workflows take this repo's files from their own commit.")


if __name__ == "__main__":
    main()
