#!/usr/bin/env bash
# C1 secrets: gitleaks over the full history of the checked-out commit.
# Usage: checks/secrets.sh <repo-dir>. Exit 0 passed, 1 violation, 2 could not check.
# Old cases: the repo's root .gitleaksignore; every fingerprint needs a '# reason' line directly above.
set -u
source "$(dirname "$0")/lib/common.sh"
need_repo "${1:-}"
load_config secrets
if [ "$(cfg_get mode)" = "off" ]; then echo "SKIPPED: secrets is off: $(cfg_get reason)"; exit 0; fi

WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"; TOOLDIR="$(mktemp -d "$WORK/checks-tools.XXXXXX")" || check_stop "no temp dir"
trap 'rm -rf "$TOOLDIR"' EXIT
GL=$(bash "$CHECKS_DIR/fetch-tool.sh" gitleaks "${CHECKS_TOOLS_DIR:-$TOOLDIR}") || exit 2

git_() { clean_env git -C "$REPO" "$@"; }
[ "$(git_ rev-parse --is-shallow-repository)" = "false" ] || check_stop "shallow clone: fetch full history (fetch-depth: 0)"
COMMITS=$(git_ rev-list --count HEAD 2>/dev/null) || check_stop "cannot count commits"
[ "${COMMITS:-0}" -gt 0 ] || check_stop "0 commits to scan"

[ -f "$REPO/.gitleaks.toml" ] && echo "note: $REPO/.gitleaks.toml is ignored by the gate (platform default rules only)"

# Old cases: each fingerprint needs a reason comment on the line directly above.
IGN="$REPO/.gitleaksignore"; BAD=0; LISTED=0
if [ -f "$IGN" ]; then
  prev=""
  while IFS= read -r line || [ -n "$line" ]; do
    t="${line#"${line%%[![:space:]]*}"}"
    case "$t" in
      "") ;;
      "#"*) ;;
      *) LISTED=$((LISTED+1))
         p="${prev#"${prev%%[![:space:]]*}"}"
         if [ "${p#\#}" = "$p" ] || [ -z "$(printf '%s' "${p#\#}" | tr -d '[:space:]')" ]; then
           check_fail "old case without a reason comment directly above: $t"; BAD=1; fi ;;
    esac
    prev="$line"
  done < "$IGN"
  [ "$BAD" -eq 0 ] || { check_fix "add a '# reason' line directly above each fingerprint in .gitleaksignore"; exit 1; }
fi

# gitleaks default (no --log-opts) scans git log with all refs per its help; set HEAD explicitly.
# Exit code 7 is used for leaks so that any other non-zero (crash, bad path) is 'could not check'.
OUT=$(mktemp "$WORK/gl.XXXXXX"); trap 'rm -rf "$TOOLDIR" "$OUT"' EXIT
START=$(date +%s); rc=0
clean_env "$GL" git "$REPO" --config "$CHECKS_DIR/gitleaks-default.toml" --ignore-gitleaks-allow \
  --log-opts HEAD --exit-code 7 --no-banner --redact --report-format json --report-path "$OUT" >"$OUT.log" 2>&1 || rc=$?
SECS=$(( $(date +%s) - START ))
case "$rc" in
  0) check_pass "no secrets in $COMMITS commits ($LISTED old cases listed, ${SECS}s)"; rm -f "$OUT.log"; exit 0 ;;
  7) check_fail "secrets found in history (commit count $COMMITS):"
     python3 -I -c 'import json,sys
for f in json.load(open(sys.argv[1]))[:20]: print("  %s:%s rule=%s fingerprint=%s" % (f["File"],f["StartLine"],f["RuleID"],f["Fingerprint"]))' "$OUT" >&2 || true
     check_fix "rotate the secret; for a reviewed false positive add its fingerprint to .gitleaksignore with a '# reason' line above"
     rm -f "$OUT.log"; exit 1 ;;
  *) tail -5 "$OUT.log" >&2; check_stop "gitleaks failed to run (exit $rc)" ;;
esac
