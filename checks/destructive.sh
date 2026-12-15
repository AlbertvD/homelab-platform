#!/usr/bin/env bash
# C2 destructive operations. Usage: checks/destructive.sh <repo-dir>. Exit 0/1/2.
set -u
source "$(dirname "$0")/lib/common.sh"
need_repo "$@"
load_config destructive
skip_if_off destructive
START=$(date +%s)
python3 -I "$CHECKS_DIR/destructive.py" "$REPO" "$CFG_JSON" "$POLICY"; rc=$?
echo "(${rc} after $(( $(date +%s) - START ))s)"
exit "$rc"
