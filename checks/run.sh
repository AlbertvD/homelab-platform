#!/usr/bin/env bash
# One local command with the same check list as the gate.
#
#   checks/run.sh <repo-dir> [--policy-ref <ref>]          run the checks the gate would run
#   checks/run.sh <repo-dir> [--policy-ref <ref>] --list   print the check set and settings, run nothing
#   checks/run.sh <repo-dir> [--policy-ref <ref>] --list --block
#                                                          the same as a short markdown block ("already
#                                                          enforced by the gate") for REVIEW.md to point at
#
# The policy (platform.config.json, .gitleaksignore, platform-old-cases/) is read from the default branch's
# tip, never from the working tree: origin/HEAD says which branch that is, and --policy-ref <ref> picks
# another commit (local runs only). Which commit was used, and when origin was last fetched, is printed.
# The checks run on a throwaway worktree of HEAD, so C5 (which deletes node_modules and installs) never
# touches the given directory, and only committed work is checked, as in the gate. Uncommitted changes are
# reported and not checked. Exit code: 0 all passed, 1 a violation, 2 a check could not run (2 wins).
# A check is never skipped because a tool is missing: that is exit 2 (checks fetch their own pinned tools).
set -u
source "$(dirname "$0")/lib/common.sh"

REPO_ARG=""; REF=""; LIST=false; BLOCK=false
while [ $# -gt 0 ]; do
  case "$1" in
    --policy-ref) [ $# -ge 2 ] || check_stop "--policy-ref needs a ref"; REF="$2"; shift 2 ;;
    --list) LIST=true; shift ;;
    --block) BLOCK=true; shift ;;
    --*) check_stop "unknown option: $1" ;;
    *) [ -z "$REPO_ARG" ] || check_stop "unexpected argument: $1"; REPO_ARG="$1"; shift ;;
  esac
done
[ -n "$REPO_ARG" ] && [ -d "$REPO_ARG" ] || check_stop "usage: run.sh <repo-dir> [--policy-ref <ref>] [--list [--block]]"
$BLOCK && ! $LIST && check_stop "--block goes with --list"
for t in python3 git curl tar; do command -v "$t" >/dev/null 2>&1 || check_stop "$t is not installed here; the gate needs it, so this run cannot stand in for it"; done
REPO="$(cd "$REPO_ARG" && pwd)"

pargs=("$REPO"); [ -z "$REF" ] || pargs+=(--policy-ref "$REF")
POL=$(bash "$CHECKS_DIR/policy.sh" "${pargs[@]}") || exit 2
read -r PSHA PDIR <<<"$POL"
WT=""
cleanup() { [ -z "$WT" ] || { clean_env git -C "$REPO" worktree remove --force "$WT" >/dev/null 2>&1; clean_env git -C "$REPO" worktree prune >/dev/null 2>&1; }; rm -rf "$PDIR" "${WTPARENT:-}"; }
trap cleanup EXIT

if $LIST; then
  if $BLOCK; then python3 -I "$CHECKS_DIR/validate-config.py" "$PDIR" --block --policy-sha "$PSHA" || exit 2
  else python3 -I "$CHECKS_DIR/validate-config.py" "$PDIR" || exit 2; fi
  exit 0
fi

CONF=$(python3 -I "$CHECKS_DIR/validate-config.py" "$PDIR") || { printf '%s\n' "$CONF" >&2; exit 2; }
echo "== what the gate would run (policy $PSHA)"; printf '%s\n' "$CONF" | sed 's/^/   /'

[ -z "$(clean_env git -C "$REPO" status --porcelain 2>/dev/null)" ] || echo "note: uncommitted or untracked changes are not checked; the gate checks commits (run again after committing)"
WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"; WTPARENT=$(mktemp -d "$WORK/run-wt.XXXXXX") || check_stop "no temp dir"
WT="$WTPARENT/tree"
clean_env git -C "$REPO" worktree add -q --detach "$WT" HEAD >/dev/null 2>&1 || { WT=""; check_stop "cannot make a temporary worktree of HEAD (does the repo have a commit?)"; }

WORST=0; SUMMARY=""
for c in secrets destructive build controls dberrors rules access; do
  case "$c" in secrets) script=secrets.sh ;; destructive) script=destructive.sh ;; build) script=build.sh ;; controls) script=controls.sh ;; dberrors) script=dberrors.sh ;; rules) script=rules.sh ;; access) script=access.sh ;; esac
  if printf '%s\n' "$CONF" | grep -qx "run.$c=true"; then
    echo; echo "== $c"
    bash "$CHECKS_DIR/$script" "$WT" --policy-dir "$PDIR"; rc=$?
    case "$rc" in 0) r=passed ;; 1) r="VIOLATION" ;; *) r="COULD NOT CHECK"; rc=2 ;; esac
    [ "$rc" -le "$WORST" ] || WORST=$rc
  elif printf '%s\n' "$CONF" | grep -qx "run.$c=false"; then
    echo; echo "== $c: off by policy (see the reason in the settings above)"; r="off"
  else check_stop "the validator printed no run.$c line"; fi
  SUMMARY="$SUMMARY$(printf '  %-12s %s' "$c" "$r")
"
done
echo; echo "== summary (policy $PSHA)"; printf '%s' "$SUMMARY"
case "$WORST" in 0) echo "all expected checks passed" ;; 1) echo "at least one violation: the gate would be red" >&2 ;; *) echo "at least one check could not run: the gate would be red" >&2 ;; esac
exit "$WORST"
