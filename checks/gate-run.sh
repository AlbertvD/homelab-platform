#!/usr/bin/env bash
# What each job of the gate runs: one group of checks, under one policy.
#
# Usage: checks/gate-run.sh <small|dberrors|build> <app-dir> --event-file <event.json>
# policy.sh decides whether the event is one the gate runs on and which commit's policy applies; the policy is read
# and validated once. The small group first writes the top of the run summary (summary.py). Each check of the group
# then prints '<check>: off by policy', or runs with --must-run between '::stop-commands::<random token>' and the line
# that resumes commands, so text from the branch (file names, matched lines) cannot make the runner act on a '::'
# command. A failed check does not stop the next one. A table of results ends the run, also in the summary.
# Exit 0: every check of the group that is on ran and passed. 1: a violation. 2: could not check (2 wins over 1).
#
# The whole body is one function called on the last line, which ends in 'exit' (as build.sh): C5 runs repo code, and
# nothing it writes into this file is read.
set -u
source "$(dirname "$0")/lib/common.sh"

# <C-number> <check> <group>, in run order. The one home of this mapping (the platform's tests read it).
CHECKS_TABLE="
C1 secrets small
C2 destructive small
C7 controls small
C8 rules small
C3 access small
C6 dberrors dberrors
C5 build build
"

token() { python3 -I -c 'import secrets; print(secrets.token_hex(16))' || check_stop "no random token"; }

main() {
  local usage="usage: gate-run.sh <small|dberrors|build> <app-dir> --event-file <json>"
  local group="${1:-}" app="" event="" checks pol psha pdir valid c rc r t table="" worst=0 expected=0 passed=0
  [ $# -gt 0 ] && shift
  checks=$(awk -v g="$group" '$3==g {print $2}' <<<"$CHECKS_TABLE")
  [ -n "$checks" ] || check_stop "$usage (group '$group' is not one of them)"
  while [ $# -gt 0 ]; do
    case "$1" in
      --event-file) [ $# -ge 2 ] || check_stop "--event-file needs a file"; event="$2"; shift 2 ;;
      --*) check_stop "unknown option: $1" ;;
      *) [ -z "$app" ] || check_stop "unexpected argument: $1"; app="$1"; shift ;;
    esac
  done
  [ -n "$app" ] && [ -d "$app" ] && [ -n "$event" ] || check_stop "$usage"

  pol=$(bash "$CHECKS_DIR/policy.sh" "$app" --event-file "$event") || exit 2
  read -r psha pdir <<<"$pol"
  trap "rm -rf '$pdir' '$pdir.err'" EXIT
  if ! valid=$(python3 -I "$CHECKS_DIR/validate-config.py" "$pdir" --github-output 2>"$pdir.err"); then
    # the errors quote the policy text, so they are shown only as plain text
    t=$(token) || exit 2
    echo "COULD NOT CHECK: the policy config (platform.config.json at $psha) is invalid; the errors follow, shown as plain text:"
    echo "::stop-commands::$t"; sed 's/^/| /' "$pdir.err"; echo "::$t::"
    echo "  fix: see docs/gate.md for the config format"
    exit 2
  fi
  # branch text in the summary goes to its file only, never to the job log
  if [ "$group" = small ]; then
    python3 -I "$CHECKS_DIR/summary.py" --app "$app" --policy-dir "$pdir" --event-file "$event" --policy-sha "$psha" \
      >>"${GITHUB_STEP_SUMMARY:-/dev/null}" || check_stop "cannot write the top of the run summary"
  fi

  echo "gate: group $group under policy $psha"
  for c in $checks; do
    if grep -qx "run_$c=false" <<<"$valid"; then
      echo "$c: off by policy"; r="off by policy"
    elif grep -qx "run_$c=true" <<<"$valid"; then
      expected=$((expected+1))
      t=$(token) || exit 2
      echo "== $c"; echo "::stop-commands::$t"
      bash "$CHECKS_DIR/$c.sh" "$app" --policy-dir "$pdir" --must-run; rc=$?
      printf '\n::%s::\n' "$t"
      case "$rc" in
        0) r="passed"; passed=$((passed+1)) ;;
        1) r="VIOLATION" ;;
        *) r="COULD NOT CHECK"; rc=2 ;;
      esac
      [ "$rc" -le "$worst" ] || worst=$rc
    else check_stop "the validator printed no run_$c line"; fi
    table="$table$(printf '  %-12s %s' "$c" "$r")"$'\n'
  done
  [ "$worst" -ne 0 ] || [ "$passed" -eq "$expected" ] || worst=2

  printf '\n== results (%s, policy %s)\n%s' "$group" "$psha" "$table"
  printf '\n### Gate results: %s\n```text\n%s```\n' "$group" "$table" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
  # only the small group speaks for the whole policy: another group being off is normal
  if [ "$group" = small ] && ! grep -q '=true$' <<<"$valid"; then
    echo "::warning::the policy switches every check off: 0 checks ran"
    echo "WARNING: the policy switches every check off: 0 checks ran" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
  fi
  exit "$worst"
}

main "$@"; exit $?
