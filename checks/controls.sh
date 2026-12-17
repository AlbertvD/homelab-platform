#!/usr/bin/env bash
# C7 controls come from the component library. Usage: checks/controls.sh <repo-dir>. Exit 0/1/2.
set -u
source "$(dirname "$0")/lib/common.sh"
need_repo "$@"
load_config controls
skip_if_off controls
START=$(date +%s)
python3 -I "$CHECKS_DIR/controls.py" "$REPO" "$CFG_JSON" "$POLICY"; rc=$?
echo "(${rc} after $(( $(date +%s) - START ))s)"
exit "$rc"
