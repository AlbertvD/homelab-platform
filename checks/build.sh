#!/usr/bin/env bash
# C5 typecheck, tests, build. Usage: checks/build.sh <repo-dir>. Exit 0 passed, 1 violation, 2 could not check.
# node and bun come from fetch-tool (pinned, checksummed) and are put FIRST on PATH via symlinks in a
# fresh temp dir; the configured commands run with a clean environment. 'Tests that test nothing'
# is not checked yet (plan step 3a).
set -u
source "$(dirname "$0")/lib/common.sh"
need_repo "${1:-}"
load_config build
if [ "$(cfg_get mode)" = "off" ]; then echo "SKIPPED: build is off: $(cfg_get reason)"; exit 0; fi
WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"; TOOLDIR="$(mktemp -d "$WORK/checks-tools.XXXXXX")" || check_stop "no temp dir"
trap 'rm -rf "$TOOLDIR"' EXIT
START=$(date +%s)

CMDS=$(cfg_get commands); PROJ=$(python3 -I "$CHECKS_DIR/build-projects.py" "$REPO" "$CFG_JSON") || exit 2
[ "$(python3 -I -c 'import json,sys;print(len(json.loads(sys.argv[1])))' "$CMDS")" -gt 0 ] || check_stop "no commands configured"
echo "scope: commands=$CMDS"; echo "scope: projects:"; printf '%s\n' "$PROJ" | sed 's/^/  /'

# versions: config may only name the pinned version (a checksum exists for nothing else)
for t in node bun; do
  want=$(python3 -I -c 'import json,sys;print(json.loads(sys.argv[1]).get(sys.argv[2],""))' "$CFG_JSON" "$t")
  have=$(awk -F'\t' -v n="$t" '$1==n{print $2; exit}' "${CHECKS_TOOLS_FILE:-$CHECKS_DIR/tools.tsv}")
  [ -z "$want" ] || [ "$want" = "$have" ] || check_stop "checks.build.$t=$want is not pinned (only $have has a checksum in checks/tools.tsv)"
done
pm=$(python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1]+"/package.json")).get("packageManager",""))
except Exception: print("")' "$REPO")
case "$pm" in bun@*) [ "${pm#bun@}" = "$(awk -F'\t' '$1=="bun"{print $2;exit}' "$CHECKS_DIR/tools.tsv")" ] || echo "note: packageManager says $pm; the gate uses its pinned bun";; esac

FETCHDIR="${CHECKS_TOOLS_DIR:-$TOOLDIR}"  # tests share one download dir; CI never sets it
NODE=$(bash "$CHECKS_DIR/fetch-tool.sh" node "$FETCHDIR") || exit 2
BUN=$(bash "$CHECKS_DIR/fetch-tool.sh" bun "$FETCHDIR") || exit 2
mkdir -p "$TOOLDIR/bin"; ln -s "$NODE" "$TOOLDIR/bin/node"; ln -s "$BUN" "$TOOLDIR/bin/bun"; ln -s "$BUN" "$TOOLDIR/bin/bunx"
run() { ( cd "$REPO" && env -i PATH="$TOOLDIR/bin:/usr/bin:/bin" HOME="$TOOLDIR/home" LANG=C CI=1 TMPDIR="$TOOLDIR" "$@" </dev/null ); }
mkdir -p "$TOOLDIR/home"

TRACKED=$(clean_env git -C "$REPO" ls-files -z | tr '\0' '\n' | grep -E '(^|/)node_modules(/|$)' | head -5 || true)
if [ -n "$TRACKED" ]; then check_fail "tracked node_modules in the repo:"; printf '%s\n' "$TRACKED" | sed 's/^/  /' >&2
  check_fix "git rm -r --cached the node_modules folder and add it to .gitignore"; exit 1; fi
find "$REPO" -name .git -prune -o -name node_modules -type d -prune -exec rm -rf {} + 2>/dev/null

[ -f "$REPO/bun.lock" ] || [ -f "$REPO/bun.lockb" ] || check_stop "no bun.lock: C5 needs a frozen install"
if ! run bun install --frozen-lockfile --ignore-scripts >"$TOOLDIR/install.log" 2>&1; then
  tail -15 "$TOOLDIR/install.log" >&2
  check_fail "bun install --frozen-lockfile failed"; check_fix "lockfile out of date: run bun install and commit bun.lock"; exit 1; fi
echo "installed: bun $(run bun --version), node $(run node --version)"

TSC="$REPO/node_modules/typescript/bin/tsc"
[ -f "$TSC" ] || check_stop "typescript is not installed by the repo's lockfile (needed to typecheck)"
echo "typescript $(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$REPO/node_modules/typescript/package.json") at $REPO/node_modules/typescript (from the repo's lockfile; install scripts are not run)"
python3 -I "$CHECKS_DIR/build-projects.py" "$REPO" "$CFG_JSON" --nocheck --node "$NODE" --tsc "$TSC" || exit $?
NC=$(clean_env git -C "$REPO" grep -lE '^[[:space:]]*//[[:space:]]*@ts-nocheck' -- '*.ts' '*.tsx' '*.mts' '*.cts' 2>/dev/null || true)
echo "@ts-nocheck: $(printf '%s' "$NC" | grep -c .) file(s) skip typechecking (no policy yet)"; [ -z "$NC" ] || printf '%s\n' "$NC" | head -20 | sed 's/^/  /'
while read -r kind path; do
  [ -n "$kind" ] || continue
  if [ "$kind" = "tsc-b" ]; then args=(-b "$path"); else args=(-p "$path" --noEmit); fi
  if ! run node "$TSC" "${args[@]}" >"$TOOLDIR/tsc.log" 2>&1; then
    head -30 "$TOOLDIR/tsc.log" >&2; check_fail "typecheck failed: tsc ${args[*]}"; check_fix "fix the type errors above"; exit 1; fi
  echo "typecheck ok: tsc ${args[*]}"
done <<<"$PROJ"

n=0
while IFS= read -r cmd; do
  n=$((n+1)); echo "run [$n]: $cmd"
  if ! run bash -c "$cmd"; then check_fail "command failed: $cmd"; check_fix "run it locally and fix it"; exit 1; fi
done < <(python3 -I -c 'import json,sys;print("\n".join(json.loads(sys.argv[1])))' "$CMDS")
TOTAL=$(python3 -I -c 'import json,sys;print(len(json.loads(sys.argv[1])))' "$CMDS")
[ "$n" = "$TOTAL" ] || check_stop "ran $n of $TOTAL commands"
check_pass "$n commands and $(printf '%s\n' "$PROJ" | grep -c .) projects ok in $(( $(date +%s) - START ))s (tests that test nothing: not checked until step 3a)"
