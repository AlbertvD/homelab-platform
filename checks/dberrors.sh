#!/usr/bin/env bash
# C6 database errors may not be ignored. Usage: checks/dberrors.sh <repo-dir> [--policy-dir <dir>] [--must-run].
# Exit 0 passed, 1 violation, 2 could not check.
#
# Its own job (T23 F2), the shape of C5's first half and nothing more: the pinned node and bun come from fetch-tool
# (checksummed), the repo's packages are installed with a frozen lockfile and --ignore-scripts, and then the analyser
# (checks/dberrors.cjs, the pinned node, the TypeScript the lockfile installed: same trust as C5) runs BEFORE any repo
# command. This check runs no command from the repo's config or scripts. The project list is resolved before the
# install, by the platform's own script, from the policy's checks.dberrors.projects through `references`.
set -u
source "$(dirname "$0")/lib/common.sh"

sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }

main() {
  PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
  need_repo "$@"
  load_config dberrors
  skip_if_off dberrors
  WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"; TOOLDIR="$(mktemp -d "$WORK/checks-tools.XXXXXX")" || check_stop "no temp dir"
  trap 'rm -rf "$TOOLDIR"' EXIT
  START=$(date +%s)

  # projects: the listed ones and everything they reference, with the gate's own resolution (C5's reachable_projects)
  PROJ=$(python3 -I "$CHECKS_DIR/build-projects.py" "$REPO" "$CFG_JSON" --reachable) || exit 2
  PROJ_ARR=(); while IFS= read -r _l; do [ -n "$_l" ] && PROJ_ARR+=("$_l"); done < <(printf '%s\n' "$PROJ")
  [ "${#PROJ_ARR[@]}" -gt 0 ] || check_stop "checks.dberrors.projects resolved to no project"
  echo "scope: projects (listed and referenced):"; printf '%s\n' "$PROJ" | sed 's/^/  /'
  HANDLERS=$(python3 -I -c 'import json,sys;print(json.dumps(json.loads(sys.argv[1]).get("handlers",[])))' "$CFG_JSON")

  NOTIFIERS=$(python3 -I -c 'import json,sys;print(json.dumps([n["name"] for n in json.loads(sys.argv[1]).get("notifiers",[])]))' "$CFG_JSON")

  FETCHDIR="${CHECKS_TOOLS_DIR:-$TOOLDIR}"
  NODE=$(bash "$CHECKS_DIR/fetch-tool.sh" node "$FETCHDIR") || exit 2
  BUN=$(bash "$CHECKS_DIR/fetch-tool.sh" bun "$FETCHDIR") || exit 2
  mkdir -p "$TOOLDIR/bin" "$TOOLDIR/home"; ln -s "$NODE" "$TOOLDIR/bin/node"; ln -s "$BUN" "$TOOLDIR/bin/bun"; ln -s "$BUN" "$TOOLDIR/bin/bunx"
  SUB=$(cfg_get root); APP="$REPO"; REAL="$(cd "$REPO" && pwd -P)"
  [ "$SUB" = . ] || { APP="$REPO/$SUB"; REAL="$REAL/$SUB"; }
  [ -d "$APP" ] && [ "$(cd "$APP" && pwd -P)" = "$REAL" ] || check_stop "checks.dberrors.root '$SUB' is not a folder of this repo (a link does not count)"
  run() { ( cd "$APP" && /usr/bin/env -i PATH="$TOOLDIR/bin:/usr/bin:/bin" HOME="$TOOLDIR/home" LANG=C CI=1 TMPDIR="$TOOLDIR" "$@" </dev/null ); }

  TRACKED=$(clean_env git -C "$REPO" ls-files -z | tr '\0' '\n' | grep -E '(^|/)node_modules(/|$)' | head -5 || true)
  if [ -n "$TRACKED" ]; then check_fail "tracked node_modules in the repo:"; printf '%s\n' "$TRACKED" | sed 's/^/  /' >&2
    check_fix "git rm -r --cached the node_modules folder and add it to .gitignore"; exit 1; fi
  find "$REPO" -name .git -prune -o -name node_modules -type d -prune -exec rm -rf {} + 2>/dev/null
  # which lockfile: bun.lock as before; else package-lock.json with the pinned node's own npm. In a set root, both = no guess.
  [ ! -f "$APP/npm-shrinkwrap.json" ] || check_stop "npm-shrinkwrap.json in $SUB: npm would install from it, not from the lockfile; remove it or rename it to package-lock.json"
  if [ -f "$APP/bun.lock" ] || [ -f "$APP/bun.lockb" ]; then
    [ "$SUB" = . ] || [ ! -f "$APP/package-lock.json" ] || check_stop "both bun.lock and package-lock.json in $SUB: cannot tell which one ships, keep one"
    PM=bun; INSTALL=(bun install --frozen-lockfile --ignore-scripts)
  elif [ -f "$APP/package-lock.json" ]; then
    PM=npm; INSTALL=(node "$(dirname "$NODE")/../lib/node_modules/npm/bin/npm-cli.js" ci --ignore-scripts --no-audit --no-fund --git=/usr/bin/git)
  else check_stop "no bun.lock or package-lock.json in $SUB: C6 needs a frozen install"; fi
  if ! run "${INSTALL[@]}" >"$TOOLDIR/install.log" 2>&1; then
    tail -15 "$TOOLDIR/install.log" >&2
    check_fail "frozen install with $PM failed"; check_fix "lockfile out of date: run $PM install and commit the lockfile"; exit 1; fi
  echo "installed with $PM in $SUB: node $(run node --version)"
  [ -f "$APP/node_modules/typescript/lib/typescript.js" ] || check_stop "typescript is not installed by the repo's lockfile (C6 reads types with it)"

  # the analyser: the only thing in this job that runs code from the repo's lockfile (typescript), and the last
  ANALYSIS="$TOOLDIR/analysis.json"
  args=("$REPO" "$ANALYSIS" "--root=$SUB" "--handlers=$HANDLERS" "--notifiers=$NOTIFIERS"); for p in "${PROJ_ARR[@]}"; do args+=("$p"); done
  if ! run node "$CHECKS_DIR/dberrors.cjs" "${args[@]}" >"$TOOLDIR/node.log" 2>&1; then
    tail -20 "$TOOLDIR/node.log" >&2; check_stop "the analyser failed (see above)"; fi
  [ -f "$ANALYSIS" ] || check_stop "the analyser wrote no result"
  python3 -I "$CHECKS_DIR/dberrors.py" "$REPO" "$CFG_JSON" "$POLICY" "$ANALYSIS"; rc=$?
  echo "(${rc} after $(( $(date +%s) - START ))s)"
  exit "$rc"
}
main "$@"; exit $?
