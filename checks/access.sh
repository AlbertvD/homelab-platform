#!/usr/bin/env bash
# C3 database access. Usage: checks/access.sh <repo-dir> [--policy-dir <dir>] [--must-run]. Exit 0 passed, 1 violation, 2 could not check.
#
# Its own job (the shape of C6's): a pinned Postgres build (checks/tools.tsv, sha256-checked by fetch-tool.sh) is started
# as the job user on a unix socket in a fresh temp dir (no TCP, no Docker, no sudo), checks/access-standin.sql gives it
# what Supabase provides, the repo's migrations are applied as a non-superuser role, and checks/access.py judges the
# applied end state from the catalog. The migrations are the only repo content that runs, as SQL in that throwaway
# database; psql backslash commands are refused. No repo script, no package install, no network after the tool fetch.
set -u
source "$(dirname "$0")/lib/common.sh"

main() {
  PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
  need_repo "$@"
  load_config access
  skip_if_off access
  WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
  TOOLDIR="$(mktemp -d "$WORK/ac-tools.XXXXXX")" || check_stop "no temp dir"
  RUNDIR="$(mktemp -d "$WORK/ac.XXXXXX")" || check_stop "no temp dir"
  trap 'rm -rf "$TOOLDIR" "$RUNDIR"' EXIT
  START=$(date +%s)
  PGBIN=$(bash "$CHECKS_DIR/fetch-tool.sh" postgres "${CHECKS_TOOLS_DIR:-$TOOLDIR}") || exit 2
  python3 -I "$CHECKS_DIR/access.py" "$REPO" "$CFG_JSON" "$(dirname "$PGBIN")" "$RUNDIR/w"; rc=$?
  echo "(${rc} after $(( $(date +%s) - START ))s)"
  exit "$rc"
}
main "$@"; exit $?
