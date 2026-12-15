#!/usr/bin/env bash
# C2 destructive operations. Usage: checks/destructive.sh <repo-dir>. Exit 0/1/2.
set -u
source "$(dirname "$0")/lib/common.sh"
need_repo "$@"
load_config destructive
if [ "$(cfg_get mode)" = "off" ]; then echo "SKIPPED: destructive is off: $(cfg_get reason)"; exit 0; fi
START=$(date +%s)
python3 -I "$CHECKS_DIR/destructive.py" "$REPO" "$CFG_JSON" "$POLICY"; rc=$?
echo "(${rc} after $(( $(date +%s) - START ))s)"
exit "$rc"
