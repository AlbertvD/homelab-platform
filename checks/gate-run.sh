#!/usr/bin/env bash
# What each check job runs: one check, under the policy the config job decided on.
#
# Usage: checks/gate-run.sh <secrets|destructive|build|controls|dberrors|rules|access> <app-dir> --event-file <event.json> --expect <policy-sha>
# policy.sh --expect: if the policy commit is not the one the config job saw (main moved), exit 2 before any check.
# The check runs with --must-run (a policy that says 'off' is exit 2, never SKIPPED). Its output is printed between
# '::stop-commands::<random token>' and the line that resumes commands, so text from the branch (file names,
# matched lines) cannot make the runner act on a '::' command. The exit code is the check's: 0, 1 or 2.
set -u
source "$(dirname "$0")/lib/common.sh"
WHICH="${1:-}"; [ $# -gt 0 ] && shift
case "$WHICH" in secrets|destructive|build|controls|dberrors|rules|access) ;; *) check_stop "usage: gate-run.sh <secrets|destructive|build|controls|dberrors|rules|access> <app-dir> --event-file <json> --expect <sha> (check '$WHICH' is not one of them)" ;; esac
APP=""; EVENT=""; EXPECT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --event-file) [ $# -ge 2 ] || check_stop "--event-file needs a file"; EVENT="$2"; shift 2 ;;
    --expect) [ $# -ge 2 ] || check_stop "--expect needs the config job's policy sha"; EXPECT="$2"; shift 2 ;;
    --*) check_stop "unknown option: $1" ;;
    *) [ -z "$APP" ] || check_stop "unexpected argument: $1"; APP="$1"; shift ;;
  esac
done
[ -n "$APP" ] && [ -d "$APP" ] && [ -n "$EVENT" ] || check_stop "usage: gate-run.sh <check> <app-dir> --event-file <json> --expect <sha>"
[ -n "$EXPECT" ] || check_stop "--expect <policy sha> is required: a check job must obey the policy the config job decided on"

POL=$(bash "$CHECKS_DIR/policy.sh" "$APP" --event-file "$EVENT" --expect "$EXPECT") || exit 2
read -r PSHA PDIR <<<"$POL"
trap 'rm -rf "$PDIR"' EXIT
TOKEN=$(python3 -I -c 'import secrets; print(secrets.token_hex(16))') || check_stop "no random token"
echo "gate: $WHICH under policy $PSHA"
echo "::stop-commands::$TOKEN"
bash "$CHECKS_DIR/$WHICH.sh" "$APP" --policy-dir "$PDIR" --must-run; rc=$?
echo "::$TOKEN::"
case "$rc" in 0|1) ;; *) rc=2 ;; esac
exit "$rc"
