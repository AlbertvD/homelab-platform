#!/usr/bin/env bash
# The config job's decide step: which checks run, from the policy (never from the branch), as job outputs.
#
# Usage: checks/gate-config.sh <app-dir> --event-file <event.json> --github-output <file>
# Writes to <file> (the runner's $GITHUB_OUTPUT) exactly eight lines: run_secrets, run_destructive, run_build, run_controls, run_dberrors, run_rules, run_access
# (true|false, from validate-config.py's fixed format) and policy_sha (40 hex from policy.sh). It prints no branch
# text: a failure of the config check shows the validator's errors, which quote the policy text, so they are
# printed only between '::stop-commands::<random token>' and the line that resumes commands, and nothing is
# written to <file> in that case. Exit 0, or 2.
set -u
source "$(dirname "$0")/lib/common.sh"
APP=""; EVENT=""; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --event-file) [ $# -ge 2 ] || check_stop "--event-file needs a file"; EVENT="$2"; shift 2 ;;
    --github-output) [ $# -ge 2 ] || check_stop "--github-output needs a file"; OUT="$2"; shift 2 ;;
    --*) check_stop "unknown option: $1" ;;
    *) [ -z "$APP" ] || check_stop "unexpected argument: $1"; APP="$1"; shift ;;
  esac
done
[ -n "$APP" ] && [ -d "$APP" ] && [ -n "$EVENT" ] && [ -n "$OUT" ] || check_stop "usage: gate-config.sh <app-dir> --event-file <json> --github-output <file> (the event file says which policy applies)"

POL=$(bash "$CHECKS_DIR/policy.sh" "$APP" --event-file "$EVENT") || exit 2
read -r PSHA PDIR <<<"$POL"
trap 'rm -rf "$PDIR"' EXIT

VALID=$(python3 -I "$CHECKS_DIR/validate-config.py" "$PDIR" --github-output 2>"${PDIR}.err"); rc=$?
if [ "$rc" -ne 0 ]; then
  TOKEN=$(python3 -I -c 'import secrets; print(secrets.token_hex(16))') || check_stop "no random token"
  echo "COULD NOT CHECK: the policy config (platform.config.json at $PSHA) is invalid; the errors follow, shown as plain text:"
  echo "::stop-commands::$TOKEN"
  sed 's/^/| /' "${PDIR}.err"
  echo "::$TOKEN::"
  rm -f "${PDIR}.err"
  echo "  fix: see docs/gate.md for the config format"
  exit 2
fi
rm -f "${PDIR}.err"
# the validator's lines are exactly run_<check>=true|false; anything else is refused here too
EXPECTED=$'run_secrets=true|false\nrun_destructive=true|false\nrun_build=true|false\nrun_controls=true|false\nrun_dberrors=true|false\nrun_rules=true|false\nrun_access=true|false'
n=0
while IFS= read -r l; do
  n=$((n+1))
  case "$n:$l" in
    1:run_secrets=true|1:run_secrets=false|2:run_destructive=true|2:run_destructive=false|3:run_build=true|3:run_build=false|4:run_controls=true|4:run_controls=false|5:run_dberrors=true|5:run_dberrors=false|6:run_rules=true|6:run_rules=false|7:run_access=true|7:run_access=false) ;;
    *) check_stop "the validator printed an unexpected line (expected: $(printf '%s' "$EXPECTED" | tr '\n' ' '))" ;;
  esac
done <<<"$VALID"
[ "$n" -eq 7 ] || check_stop "the validator printed $n lines, expected 7"
{ printf '%s\n' "$VALID"; printf 'policy_sha=%s\n' "$PSHA"; } >> "$OUT" || check_stop "cannot write $OUT"
echo "config: policy $PSHA"; printf '%s\n' "$VALID" | sed 's/^/config: /'
