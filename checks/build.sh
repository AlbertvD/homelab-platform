#!/usr/bin/env bash
# C5 typecheck, tests, build. Usage: checks/build.sh <repo-dir> [--policy-dir <dir>] [--must-run].
# Exit 0 passed, 1 violation, 2 could not check.
# node and bun come from fetch-tool (pinned, checksummed) and are put FIRST on PATH via symlinks in a
# fresh temp dir; the configured commands run with a clean environment. With checks.build.tests =
# {"runner":"vitest"} the check runs the repo's vitest itself, with the check's own flags and reporter: a run with
# no tests, or a test that passes without an assertion (or a passed test.fails), is red. Not checked: whether
# tests catch breaks (mutation testing).
#
# The commands are repo code. This script is written so that they cannot change what it does next:
#   - the whole body is one function called on the last line (the shell has parsed all of it before the
#     first command runs, and the last line also ends in 'exit', so text added to the file is never read);
#   - the commands are read into an array before anything else runs, and nothing is read from a pipe or from
#     disk after the first repo code has run (the lockfile's own tsc counts as repo code);
#   - each command runs as '/bin/bash -c' (absolute), never as a 'bash' found through PATH;
#   - before every typecheck and every command the tools are verified against what was recorded when they were
#     fetched: the sha256 of node and bun and where each symlink points (a mismatch is 'could not check', 2),
#     and anything else found in the tool dir is removed.
#
# The test run: vitest comes from the repo's lockfile (same trust as tsc). The flags come from this script, not the
# repo's config or script; the result is a per-run exit code set by a reporter this script writes (sha256 recorded,
# verified like the tools). Exit 0 means the reporter did not run: 'could not check'. In-process repo code (a vitest
# config plugin, a globalSetup) can still change any result: the target is mistakes and config changes, not a
# hostile branch, the same line as below. The reporter forces expect.requireAssertions on every vitest project (the
# CLI flag reaches only the root config, so test.projects would turn it off) and gives no pass if any project lacks it;
# a test object without a string options.mode means the reporter API is not recognised: could not check (2).
# Limits: 'a test without an assertion' means without an expect(...) call: expect(x) with no matcher counts. In a
# test.concurrent test the global expect shares one counter, so a zero-assertion concurrent test can pass on another
# test's count; vitest's docs say to use the test context's expect there. The reporter cannot close that.
#
# Limits (stated, not closed): commands run as the same user as this check, so a command can still make LATER
# C5 commands pass by other means (a background process that outlives it, files the next command trusts, the
# system tools in /usr/bin if that user may write them: on ubuntu-latest that user has sudo, on a CI container it
# may be root). Isolation is per job, not per command. Commands also share the checked-out tree.
set -u
source "$(dirname "$0")/lib/common.sh"

sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }

# Compare the tools with what fetch time recorded (shell variables: no command can edit those).
verify_tools() {
  local n got
  if [ -L "$TOOLDIR/bin" ] || [ ! -d "$TOOLDIR/bin" ]; then check_stop "tool directory $TOOLDIR/bin was replaced during the run (changed during the run)"; fi
  for pair in "node:$NODE" "bun:$BUN" "bunx:$BUN"; do
    n="${pair%%:*}"; got="$(readlink "$TOOLDIR/bin/$n" 2>/dev/null || true)"
    [ "$got" = "${pair#*:}" ] || check_stop "tool '$n' changed during the run: its link now points at '${got:-nothing}', not '${pair#*:}'"
  done
  [ "$(sha_of "$NODE")" = "$NODE_SHA" ] || check_stop "node binary changed during the run (sha256 differs from the one recorded at fetch time)"
  [ "$(sha_of "$BUN")" = "$BUN_SHA" ] || check_stop "bun binary changed during the run (sha256 differs from the one recorded at fetch time)"
  if [ -n "${REP_SHA:-}" ]; then
    if [ -L "$TOOLDIR/c5" ] || [ -L "$TOOLDIR/c5/reporter.mjs" ] || [ "$(sha_of "$TOOLDIR/c5/reporter.mjs" 2>/dev/null)" != "$REP_SHA" ]; then
      check_stop "the C5 test reporter changed during the run (sha256 differs from the one recorded when it was written)"; fi
  fi
  local f stray=""
  for f in "$TOOLDIR/bin"/* "$TOOLDIR/bin"/.[!.]* "$TOOLDIR/bin"/..?*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    case "$(basename "$f")" in node|bun|bunx) ;; *) stray="$stray $(basename "$f")"; rm -rf "$f" ;; esac
  done
  [ -z "$stray" ] || echo "note: removed unexpected file(s) from the tool dir:$stray" >&2
}

main() {
  # the platform's own helpers (sha256sum, awk, readlink, ...) come from the system dirs, never from the job's PATH
  PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
  need_repo "$@"
  load_config build
  skip_if_off build
  WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"; TOOLDIR="$(mktemp -d "$WORK/checks-tools.XXXXXX")" || check_stop "no temp dir"
  trap 'rm -rf "$TOOLDIR"' EXIT
  START=$(date +%s)

  CMDS=$(cfg_get commands); PROJ=$(python3 -I "$CHECKS_DIR/build-projects.py" "$REPO" "$CFG_JSON") || exit 2
  # read the commands into memory now; NUL-separated so a command may contain newlines
  CMD_ARR=()
  while IFS= read -r -d '' _c; do CMD_ARR+=("$_c"); done < <(python3 -I -c 'import json,sys
for c in json.loads(sys.argv[1]): sys.stdout.write(c + "\0")' "$CMDS")
  NCMD=${#CMD_ARR[@]}
  [ "$NCMD" -gt 0 ] || check_stop "no commands configured"
  NPROJ=$(printf '%s\n' "$PROJ" | grep -c .)
  PROJ_ARR=()   # in memory before any repo code runs (no here-string temp file read afterwards)
  while IFS= read -r _l; do [ -n "$_l" ] && PROJ_ARR+=("$_l"); done < <(printf '%s\n' "$PROJ")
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
  NODE_SHA=$(sha_of "$NODE"); BUN_SHA=$(sha_of "$BUN")
  [ -n "$NODE_SHA" ] && [ -n "$BUN_SHA" ] || check_stop "cannot hash the fetched tools"
  mkdir -p "$TOOLDIR/bin"; ln -s "$NODE" "$TOOLDIR/bin/node"; ln -s "$BUN" "$TOOLDIR/bin/bun"; ln -s "$BUN" "$TOOLDIR/bin/bunx"
  mkdir -p "$TOOLDIR/home"
  # tests: read from the policy dir (base), so a branch cannot remove or change it
  TESTS_RUNNER=$(python3 -I -c 'import json,sys;print(json.loads(sys.argv[1]).get("tests",{}).get("runner",""))' "$CFG_JSON")
  TESTS_REASON=$(python3 -I -c 'import json,sys;print(json.loads(sys.argv[1]).get("tests",{}).get("reason",""))' "$CFG_JSON")
  TESTS_CONFIG=$(python3 -I -c 'import json,sys;print(json.loads(sys.argv[1]).get("tests",{}).get("config",""))' "$CFG_JSON")
  REP_SHA=""
  case "$TESTS_RUNNER" in
    ""|none|vitest) ;;
    *) check_stop "checks.build.tests.runner '$TESTS_RUNNER' is not supported (only vitest; or 'none' with a reason)" ;;
  esac
  if [ "$TESTS_RUNNER" = vitest ]; then
    SENTINEL=$(( RANDOM % 57 + 10 ))   # per run, 10..66 (below 128: a shell/signal exit is >=128; 0,1,2 stay outside); a committed process.exit(<constant>) cannot hit it. Bar-raising only.
    SENTINEL2=$(( SENTINEL + 60 ))     # second per-run code, 70..126 (disjoint from SENTINEL): the reporter does not recognise vitest's test API -> 2
    mkdir -p "$TOOLDIR/c5"
    cat > "$TOOLDIR/c5/reporter.mjs" <<REPORTER
// written by checks/build.sh for this run; imports nothing from the repo
export default class C5Reporter {
  // The CLI --expect.requireAssertions reaches only the root config; a project (test.projects) does not get it.
  // So force it on every project here, before any test runs, and check it again at the end (fail closed).
  onInit(vitest) {
    this.vitest = vitest;
    for (const p of vitest.projects) p.config.expect = { ...(p.config.expect || {}), requireAssertions: true };
  }
  onTestRunEnd(modules, errors, reason) {
    let files = 0, passed = 0, skipped = 0, bad = [], unknownApi = false;
    const projs = this.vitest ? this.vitest.projects : [];
    const guardOn = projs.length > 0 && projs.every((p) => p.config.expect && p.config.expect.requireAssertions === true);
    for (const m of modules) {
      files++;
      for (const t of m.children.allTests()) {
        if (!t.options || typeof t.options.mode !== 'string') unknownApi = true;
        const st = t.result().state;
        if (st === 'passed') { passed++; if (t.options && t.options.fails) bad.push(t.fullName + ' (test.fails passes whatever it asserts)'); }
        else if (st === 'skipped') skipped++;
      }
    }
    const ok = reason === 'passed' && errors.length === 0 && passed > 0 && bad.length === 0 && guardOn && !unknownApi;
    console.log('c5: files=' + files + ' passed=' + passed + ' skipped=' + skipped + ' reason=' + reason + ' errors=' + errors.length);
    if (passed === 0) console.log('c5: no test passed: zero files, zero tests, or everything skipped/todo/filtered out');
    for (const b of bad) console.log('c5: violation: ' + b);
    if (!guardOn) console.log('c5: violation: requireAssertions is not on for every vitest project');
    if (unknownApi) console.log('c5: reporter API not recognised: a test has no options.mode string; the .fails rule cannot be checked');
    process.exitCode = unknownApi ? $SENTINEL2 : ok ? $SENTINEL : 1;
  }
}
REPORTER
    REP_SHA=$(sha_of "$TOOLDIR/c5/reporter.mjs"); [ -n "$REP_SHA" ] || check_stop "cannot hash the C5 reporter"
  fi
  run() { ( cd "$REPO" && /usr/bin/env -i PATH="$TOOLDIR/bin:/usr/bin:/bin" HOME="$TOOLDIR/home" LANG=C CI=1 TMPDIR="$TOOLDIR" "$@" </dev/null ); }

  TRACKED=$(clean_env git -C "$REPO" ls-files -z | tr '\0' '\n' | grep -E '(^|/)node_modules(/|$)' | head -5 || true)
  if [ -n "$TRACKED" ]; then check_fail "tracked node_modules in the repo:"; printf '%s\n' "$TRACKED" | sed 's/^/  /' >&2
    check_fix "git rm -r --cached the node_modules folder and add it to .gitignore"; exit 1; fi
  find "$REPO" -name .git -prune -o -name node_modules -type d -prune -exec rm -rf {} + 2>/dev/null

  # everything below that reads the repo with git or with the platform's own scripts happens BEFORE any repo code
  [ -f "$REPO/bun.lock" ] || [ -f "$REPO/bun.lockb" ] || check_stop "no bun.lock: C5 needs a frozen install"
  NC=$(clean_env git -C "$REPO" grep -lE '^[[:space:]]*//[[:space:]]*@ts-nocheck' -- '*.ts' '*.tsx' '*.mts' '*.cts' 2>/dev/null || true)
  NCN=$(printf '%s' "$NC" | grep -c . || true)
  verify_tools
  if ! run bun install --frozen-lockfile --ignore-scripts >"$TOOLDIR/install.log" 2>&1; then
    tail -15 "$TOOLDIR/install.log" >&2
    check_fail "bun install --frozen-lockfile failed"; check_fix "lockfile out of date: run bun install and commit bun.lock"; exit 1; fi
  echo "installed: bun $(run bun --version), node $(run node --version)"

  VITEST_VERSION=""
  if [ "$TESTS_RUNNER" = vitest ]; then
    VITEST_JS="$REPO/node_modules/vitest/vitest.mjs"
    [ -f "$VITEST_JS" ] || check_stop "vitest is not installed by the repo's lockfile (checks.build.tests.runner is vitest)"
    # read before the first tsc: install ran with --ignore-scripts, no repo code has run yet
    VITEST_VERSION=$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$REPO/node_modules/vitest/package.json" 2>/dev/null) || check_stop "cannot read the installed vitest version"
    python3 -I -c 'import re,sys
v=re.match(r"(\d+)\.(\d+)\.(\d+)",sys.argv[1])
sys.exit(0 if v and tuple(map(int,v.groups()))>=(3,2,4) else 1)' "$VITEST_VERSION" || check_stop "vitest $VITEST_VERSION is older than 3.2.4, the lowest version this check was tested with"
    if [ -n "$TESTS_CONFIG" ] && [ ! -f "$REPO/$TESTS_CONFIG" ]; then check_stop "checks.build.tests.config '$TESTS_CONFIG' does not exist in the repo"; fi
    echo "vitest $VITEST_VERSION at $REPO/node_modules/vitest (from the repo's lockfile)"
  fi
  TSC="$REPO/node_modules/typescript/bin/tsc"
  [ -f "$TSC" ] || check_stop "typescript is not installed by the repo's lockfile (needed to typecheck)"
  echo "typescript $(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$REPO/node_modules/typescript/package.json") at $REPO/node_modules/typescript (from the repo's lockfile; install scripts are not run)"
  echo "@ts-nocheck: $NCN file(s) skip typechecking (no policy yet)"; [ -z "$NC" ] || printf '%s\n' "$NC" | head -20 | sed 's/^/  /'
  verify_tools
  python3 -I "$CHECKS_DIR/build-projects.py" "$REPO" "$CFG_JSON" --nocheck --node "$NODE" --tsc "$TSC" || exit $?
  # ---- from here on the repo's code has run: nothing below reads a file or a pipe except the exit codes ----
  for _l in "${PROJ_ARR[@]+"${PROJ_ARR[@]}"}"; do
    kind="${_l%% *}"; path="${_l#* }"
    if [ "$kind" = "tsc-b" ]; then args=(-b "$path"); else args=(-p "$path" --noEmit); fi
    verify_tools
    if ! run node "$TSC" "${args[@]}" >"$TOOLDIR/tsc.log" 2>&1; then
      head -30 "$TOOLDIR/tsc.log" >&2; check_fail "typecheck failed: tsc ${args[*]}"; check_fix "fix the type errors above"; exit 1; fi
    echo "typecheck ok: tsc ${args[*]}"
  done

  TESTS_NOTE="tests: not configured (checks.build.tests); not checked: whether tests catch breaks"
  if [ "$TESTS_RUNNER" = none ]; then TESTS_NOTE="tests: not checked, runner none: $TESTS_REASON"; fi
  if [ "$TESTS_RUNNER" = vitest ]; then
    vargs=(run --expect.requireAssertions --passWithNoTests=false --allowOnly=false --reporter=default --reporter="$TOOLDIR/c5/reporter.mjs")
    [ -z "$TESTS_CONFIG" ] || vargs+=(-c "$REPO/$TESTS_CONFIG")
    echo "run tests: vitest ${vargs[*]}"
    verify_tools
    run node "$VITEST_JS" "${vargs[@]}"; vrc=$?
    if [ "$vrc" -eq 0 ]; then check_stop "vitest exited 0 but the C5 reporter did not report: its result cannot be trusted (config or test code ended the run?)"
    elif [ "$vrc" -eq "$SENTINEL2" ]; then check_stop "reporter API not recognised: this vitest's test objects have no options.mode, so the C5 reporter cannot check test.fails (see the c5: lines above)"
    elif [ "$vrc" -ne "$SENTINEL" ]; then
      check_fail "tests: vitest run failed, or ran no test, or a test made no assertion (exit $vrc; see the c5: lines above)"
      check_fix "every test needs at least one expect(); at least one test must run and pass; test.fails is not allowed"; exit 1; fi
    TESTS_NOTE="tests: vitest $VITEST_VERSION ran, none empty, none without an assertion; not checked: whether tests catch breaks"
  fi

  n=0
  for cmd in "${CMD_ARR[@]}"; do
    n=$((n+1)); echo "run [$n]: $cmd"
    verify_tools
    if ! run /bin/bash -c "$cmd"; then check_fail "command failed: $cmd"; check_fix "run it locally and fix it"; exit 1; fi
  done
  [ "$n" = "$NCMD" ] || check_stop "ran $n of $NCMD commands"
  check_pass "$n commands and $NPROJ projects ok in $(( $(date +%s) - START ))s ($TESTS_NOTE)"
  exit 0
}
main "$@"; exit $?
