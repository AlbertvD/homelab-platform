#!/usr/bin/env bash
# C8 rules: the repo's .claude/rules/platform/ equals the platform's templates/rules. Usage: checks/rules.sh <repo-dir>
# Runs only when the policy opts in (checks.rules, default off). Compares committed blobs; runs no repo code. Exit 0/1/2.
set -u
source "$(dirname "$0")/lib/common.sh"
need_repo "$@"
load_config rules
skip_if_off rules
START=$(date +%s)
python3 -I "$CHECKS_DIR/rules.py" check "$REPO"; rc=$?
echo "(${rc} after $(( $(date +%s) - START ))s)"
exit "$rc"
