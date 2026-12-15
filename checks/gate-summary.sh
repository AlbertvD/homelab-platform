#!/usr/bin/env bash
# The config job's summary step: the top of the run summary, written only to a file ($GITHUB_STEP_SUMMARY).
#
# Usage: checks/gate-summary.sh <app-dir> --event-file <event.json> --expect <policy-sha> --out <file>
# Same policy as the config job (policy.sh --expect). Branch text goes to <file> inside fenced blocks (summary.py)
# and never to stdout or the job log. Exit 0, or 2.
set -u
source "$(dirname "$0")/lib/common.sh"
APP=""; EVENT=""; EXPECT=""; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --event-file) [ $# -ge 2 ] || check_stop "--event-file needs a file"; EVENT="$2"; shift 2 ;;
    --expect) [ $# -ge 2 ] || check_stop "--expect needs the policy sha"; EXPECT="$2"; shift 2 ;;
    --out) [ $# -ge 2 ] || check_stop "--out needs a file"; OUT="$2"; shift 2 ;;
    --*) check_stop "unknown option: $1" ;;
    *) [ -z "$APP" ] || check_stop "unexpected argument: $1"; APP="$1"; shift ;;
  esac
done
[ -n "$APP" ] && [ -d "$APP" ] && [ -n "$EVENT" ] && [ -n "$EXPECT" ] && [ -n "$OUT" ] || check_stop "usage: gate-summary.sh <app-dir> --event-file <json> --expect <sha> --out <file>"
POL=$(bash "$CHECKS_DIR/policy.sh" "$APP" --event-file "$EVENT" --expect "$EXPECT") || exit 2
read -r PSHA PDIR <<<"$POL"
trap 'rm -rf "$PDIR"' EXIT
TMPOUT=$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/summary.XXXXXX") || check_stop "no temp file"
trap 'rm -rf "$PDIR" "$TMPOUT"' EXIT
python3 -I "$CHECKS_DIR/summary.py" --app "$APP" --policy-dir "$PDIR" --event-file "$EVENT" --policy-sha "$PSHA" >"$TMPOUT" || exit 2
cat "$TMPOUT" >> "$OUT" || check_stop "cannot write $OUT"
echo "summary: written ($(wc -l <"$TMPOUT" | tr -d ' ') lines) to the run summary"
