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

# Repo dir argument: must be a directory holding a git work tree.
need_repo() {
  local d="${1:-}"
  [ -n "$d" ] && [ -d "$d" ] || check_stop "usage: $(basename "$0") <repo-dir>"
  REPO="$(cd "$d" && pwd)"
  clean_env git -C "$REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || check_stop "$REPO is not a git work tree"
}

# Validate config once, load per-check settings as JSON into $CFG_JSON.
load_config() {
  local check="$1" out rc=0
  out=$(python3 -I "$CHECKS_DIR/validate-config.py" "$REPO" --check "$check" --json) || rc=$?
  [ "$rc" -eq 0 ] || { printf '%s\n' "$out" >&2; exit 2; }
  CFG_JSON="$out"
}
cfg_get() { python3 -I -c 'import json,sys; d=json.loads(sys.argv[1]); v=d
for k in sys.argv[2].split("."): v=v[k]
print(v if not isinstance(v,(list,dict)) else json.dumps(v))' "$CFG_JSON" "$1"; }
