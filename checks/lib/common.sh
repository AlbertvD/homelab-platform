# shellcheck shell=bash
# Shared helpers for checks/*.sh. Result contract: 0 passed, 1 violation, 2 could not check.
# Sourced; never run on its own.

CHECKS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

check_pass()  { echo "PASS: $*"; }
check_fail()  { echo "FAIL: $*" >&2; }
check_fix()   { echo "  fix: $*" >&2; }
check_stop()  { echo "COULD NOT CHECK: $*" >&2; exit 2; }

# Run a child with a clean environment: no GIT_* and no secrets from the caller.
clean_env() {
  env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin:${CLEAN_EXTRA_PATH:-}" HOME="${HOME:-/tmp}" \
    LANG=C TMPDIR="${TMPDIR:-/tmp}" "$@"
}

# C1 needs a git that knows --attr-source / GIT_ATTR_SOURCE (git 2.41). The minimum is the git row of tools.tsv
# (CHECKS_TOOLS_FILE overrides the file). The version is read from the git C1 really runs: clean_env git, i.e. the
# /usr/bin git, not the caller's PATH git. CHECKS_GIT_VERSION_CMD replaces the program (tests). Exit 2 below it.
# 'git version 2.54.0 (Apple Git-157)' and '2.46.0.rc0' both parse as X.Y[.Z]; compared with sort -V.
require_git_min() {
  local min="${1:-}" txt have
  if [ -z "$min" ]; then
    min=$(awk -F'\t' '$1=="git" && $3=="system" {print $2; exit}' "${CHECKS_TOOLS_FILE:-$CHECKS_DIR/tools.tsv}")
    min="${min#>=}"
  fi
  printf '%s' "$min" | grep -qE '^[0-9]+\.[0-9]+(\.[0-9]+)?$' || check_stop "no git minimum in tools.tsv (a 'git >=X.Y system' row)"
  txt=$(clean_env "${CHECKS_GIT_VERSION_CMD:-git}" --version 2>&1) || check_stop "cannot run git --version"
  have=$(printf '%s\n' "$txt" | sed -n 's/^git version \([0-9][0-9]*\.[0-9][0-9]*\(\.[0-9][0-9]*\)\{0,1\}\).*/\1/p' | head -1)
  [ -n "$have" ] || check_stop "cannot read the git version from: $txt"
  [ "$(printf '%s\n%s\n' "$min" "$have" | sort -V | head -1)" = "$min" ] \
    || check_stop "git $have is older than $min (tools.tsv); C1 needs GIT_ATTR_SOURCE (git 2.41) to read history without .gitattributes"
}

# Arguments: <repo-dir> [--policy-dir <dir>] [--must-run].
# --must-run: the gate expected this check to run, so a policy that says 'off' is exit 2, never SKIPPED (V8-8).
# REPO is the checked-out tree. POLICY is where platform.config.json, .gitleaksignore and platform-old-cases/
# are read from: the gate gives the default branch's copy (checks/policy.sh); local runs default to the repo.
need_repo() {
  local d="" pol=""; MUST_RUN=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --policy-dir) [ $# -ge 2 ] || check_stop "--policy-dir needs a directory"; pol="$2"; shift 2 ;;
      --must-run) MUST_RUN=true; shift ;;
      --*) check_stop "unknown option: $1" ;;
      *) [ -z "$d" ] || check_stop "unexpected argument: $1"; d="$1"; shift ;;
    esac
  done
  [ -n "$d" ] && [ -d "$d" ] || check_stop "usage: $(basename "$0") <repo-dir> [--policy-dir <dir>] [--must-run]"
  REPO="$(cd "$d" && pwd)"
  clean_env git -C "$REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || check_stop "$REPO is not a git work tree"
  if [ -n "$pol" ]; then
    [ -d "$pol" ] || check_stop "policy dir $pol is not a directory"
    POLICY="$(cd "$pol" && pwd)"
    echo "policy: reading config, old cases and allowlists from $POLICY (not from the checked-out tree)"
  else POLICY="$REPO"; fi
}

# Validate config once (from the policy dir), load per-check settings as JSON into $CFG_JSON.
load_config() {
  local check="$1" out rc=0
  out=$(python3 -I "$CHECKS_DIR/validate-config.py" "$POLICY" --check "$check" --json) || rc=$?
  [ "$rc" -eq 0 ] || { printf '%s\n' "$out" >&2; exit 2; }
  CFG_JSON="$out"
}
cfg_get() { python3 -I -c 'import json,sys; d=json.loads(sys.argv[1]); v=d
for k in sys.argv[2].split("."): v=v[k]
print(v if not isinstance(v,(list,dict)) else json.dumps(v))' "$CFG_JSON" "$1"; }

# After load_config: a check whose mode is off ends here with SKIPPED (0), or with 2 under --must-run.
skip_if_off() {
  [ "$(cfg_get mode)" = "off" ] || return 0
  [ "$MUST_RUN" != true ] || check_stop "$1 is off in the policy, but the gate required it to run (--must-run)"
  echo "SKIPPED: $1 is off: $(cfg_get reason)"; exit 0
}
