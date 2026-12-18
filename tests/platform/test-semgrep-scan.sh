#!/usr/bin/env bash
# Tests for evals/semgrep-scan.sh, with local rules so nothing is downloaded.
#
# The samples are copied to a temporary folder first: semgrep skips folders
# named tests/, so a sample scanned in place would never be read.
#
# Cases with a stand-in "semgrep" cover what the real one cannot be made to do.
# Cases that need the real semgrep are skipped without it, except in CI.

set -euo pipefail

PLATFORM_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
SCAN="$PLATFORM_DIR/evals/semgrep-scan.sh"
FIXTURES="$PLATFORM_DIR/tests/platform/fixtures/semgrep"
ROW_VERSION="$(awk -F'\t' '$1=="semgrep" && $3=="pypi-linux-x64" {print $2; exit}' "$PLATFORM_DIR/checks/tools.tsv")"
[[ -n "$ROW_VERSION" ]] || { echo "FAIL: no semgrep row in checks/tools.tsv"; exit 1; }

PASS=0
FAIL=0

WORK="$(mktemp -d /tmp/semgrep-test.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
cp -R "$FIXTURES/." "$WORK/"
mkdir "$WORK/empty" "$WORK/stubs"

# scan <folder> [VAR=value ...]: sets RC, OUT, SUMMARY and COUNT
scan() {
  local target="$1"; shift
  : > "$WORK/summary.md"
  : > "$WORK/output"
  RC=0
  OUT=$(env SEMGREP_CONFIG="$WORK/rules.yml" SEMGREP_SEVERITY=WARNING \
    SEMGREP_EXCLUDE="" SEMGREP_EXTRA_RULESETS="" RESULTS_DIR="$WORK/results" \
    GITHUB_OUTPUT="$WORK/output" GITHUB_STEP_SUMMARY="$WORK/summary.md" \
    "$@" bash "$SCAN" "$WORK/$target" 2>&1) || RC=$?
  SUMMARY=$(cat "$WORK/summary.md")
  COUNT=$(sed -n 's/^findings_count=//p' "$WORK/output")
}

check() {
  local description="$1"; shift
  if "$@"; then
    echo "PASS: $description"
    PASS=$((PASS + 1))
  else
    echo "FAIL: $description (exit $RC, count '$COUNT')"
    printf '%s\n' "$OUT" | tail -15 | sed 's/^/    /'
    FAIL=$((FAIL + 1))
  fi
}

green() { [[ "$RC" -eq 0 && "$COUNT" == "$1" ]]; }
red() { [[ "$RC" -eq 1 && "$OUT" == *"$1"* && "$SUMMARY" == *"did not run properly"* ]]; }
says() { [[ "$SUMMARY" == *"$1"* ]]; }
says_not() { [[ -n "$SUMMARY" && "$SUMMARY" != *"$1"* ]]; }
logs() { [[ "$OUT" == *"$1"* ]]; }

# stub <name> <body>: a folder holding a stand-in semgrep, for PATH
stub() {
  mkdir -p "$WORK/stubs/$1"
  printf '#!/usr/bin/env bash\nfor a in "$@"; do [[ "$a" == --json-output=* ]] && JSON="${a#*=}"; done\n%s\n' "$2" \
    > "$WORK/stubs/$1/semgrep"
  chmod +x "$WORK/stubs/$1/semgrep"
  echo "PATH=$WORK/stubs/$1:$PATH"
}

result() { # one finding of the given severity, one scanned file
  printf '{"results":[{"check_id":"r","path":"a.py","start":{"line":1},"extra":{"severity":"%s"}}],"paths":{"scanned":["a.py"]},"errors":[]}' "$1"
}

echo ""
echo "--- Semgrep scan tests ---"
echo ""

scan clean "$(stub nofile 'exit 0')"
check "no result file is red" red "no result file"

mkdir -p "$WORK/results"
result ERROR > "$WORK/results/semgrep.json"
scan clean "$(stub stale 'exit 0')"
check "a result file left by an earlier run does not count" red "no result file"

scan clean "$(stub garbage 'echo "not json" > "$JSON"')"
check "an invalid result file is red" red "not a valid result"

scan clean "$(stub halfjson 'echo "{}" > "$JSON"')"
check "a result file without results is red" red "not a valid result"

scan clean "$(stub crash "echo '$(result ERROR)' > \"\$JSON\"; exit 7")"
check "another exit code is red, even with a result file" red "exited with code 7"

scan clean "$(stub one "echo '$(result ERROR)' > \"\$JSON\"; exit 1")"
check "exit code 1 is a scan that ran" green 1

scan clean "$(stub unknown "echo '$(result SOMETHING_NEW)' > \"\$JSON\"")" SEMGREP_SEVERITY=CRITICAL
check "an unknown severity counts as highest" green 1

scan clean SEMGREP_SEVERITY=loud "$(stub ok "echo '$(result ERROR)' > \"\$JSON\"")"
check "an unknown severity input is red" red "unknown severity"

# Files semgrep gave up on: the shape it really writes (level warn, exit 0)
gave_up() { # gave_up <type> <level> <file> ...: a.py and big.py were scanned
  local type="$1" level="$2" errors="" file
  shift 2
  for file in "$@"; do
    errors+="${errors:+,}{\"type\":\"$type\",\"level\":\"$level\",\"path\":\"$file\"}"
  done
  printf '{"results":[],"paths":{"scanned":["a.py","big.py"]},"errors":[%s]}' "$errors"
}
partly() { stub "$1" "echo '$2' > \"\$JSON\""; }

scan clean "$(partly timeout "$(gave_up Timeout warn big.py big.py)")"
check "one of two files timed out: green" green 0
check "  ...the headline says so" says "No findings in 2 files, 1 of them not or only partly scanned"
check "  ...the summary names the file" says '`big.py`'
check "  ...and so does the log" logs "not or only partly scanned: big.py"

scan clean "$(partly newkind "$(gave_up "Something new" warn big.py)")"
check "an unknown kind of error counts the same" says "1 of them not or only partly scanned"

scan clean "$(partly alltimeout "$(gave_up Timeout warn a.py big.py)")"
check "all files timed out: red" red "not or only partly scanned: every file"

scan clean "$(partly errorlevel "$(gave_up "Fatal error" error big.py)")"
check "an error of level error is red, also with exit code 0" red "semgrep reported an error"

scan clean "$(partly syntax "$(gave_up "Syntax error" warn a.py big.py)")"
check "files that cannot be parsed are not 'partly scanned'" green 0
check "  ...only counted as unparsed" says_not "not or only partly"

mkdir "$WORK/ownignore"
cp "$WORK/clean/a.py" "$WORK/ownignore/"
echo "src/" > "$WORK/ownignore/.semgrepignore"
scan ownignore "$(stub ok2 "echo '$(result ERROR)' > \"\$JSON\"")"
check "an own .semgrepignore is said to decide" says "the repo's own .semgrepignore decides"
check "  ...instead of the default list" says_not "semgrep skips by default"

scan clean "$(stub ok3 "echo '$(result ERROR)' > \"\$JSON\"")"
check "nosemgrep is mentioned" says "nosemgrep"

scan clean SEMGREP_EXTRA_RULESETS='p/ok,not valid!' "$(stub ok4 "echo '$(result ERROR)' > \"\$JSON\"")"
check "an invalid extra ruleset is red" red "invalid extra ruleset"

if ! command -v semgrep >/dev/null; then
  if [[ -n "${CI:-}" ]]; then
    echo "FAIL: semgrep is not installed, and CI is set"
    exit 1
  fi
  echo ""
  echo "!!! SKIPPED: the tests with the real semgrep. It is not installed (checks/tools.tsv says $ROW_VERSION)."
  echo ""
else
  REAL="$(command -v semgrep)"
  HAVE_VERSION="$("$REAL" --version | tail -1)"
  echo "semgrep $HAVE_VERSION"
  if [[ "$HAVE_VERSION" != "$ROW_VERSION" ]]; then
    echo "!!! the semgrep on PATH ($REAL) is $HAVE_VERSION, checks/tools.tsv says $ROW_VERSION"
    if [[ -n "${CI:-}" ]]; then echo "FAIL: on CI the semgrep must be the row's"; exit 1; fi
  fi

  scan error
  check "a known ERROR is found" green 1
  check "  ...and listed with its rule and place" says "sample-error"

  scan warning
  check "a known WARNING is found" green 1

  scan warning SEMGREP_SEVERITY=ERROR
  check "severity ERROR leaves the WARNING out" green 0
  check "  ...and says it was not counted" says "1 below ERROR"

  # One finding each of INFO, LOW, WARNING, MEDIUM, ERROR, HIGH, CRITICAL
  scan severities SEMGREP_SEVERITY=INFO
  check "severity INFO counts all seven" green 7
  scan severities SEMGREP_SEVERITY=
  check "no severity means WARNING: MEDIUM in, LOW out" green 5
  scan severities SEMGREP_SEVERITY=error
  check "severity ERROR counts ERROR, HIGH and CRITICAL" green 3
  scan severities SEMGREP_SEVERITY=CRITICAL
  check "severity CRITICAL counts one" green 1

  scan clean
  check "a clean file is green with 0 findings" green 0
  check "  ...says how many files were scanned" says "No findings in 1 files"
  check "  ...says what is not scanned" says "Not scanned: test folders"

  scan empty
  check "an empty folder is red" red "0 files were scanned"

  scan clean SEMGREP_CONFIG="$WORK/broken-rules.yml"
  check "a broken rules file is red" red "exited with code"

  scan clean "$(stub badoption "exec '$REAL' \"\$@\" --no-such-option")"
  check "an unknown option is red" red "exited with code 2"

  # The command line semgrep.yml used to run
  scan error "$(stub oldcommand "exec '$REAL' scan --config '$WORK/rules.yml' --severity WARNING \
    --json --json-output \"\$JSON\" --sarif --sarif-output \"\$JSON.sarif\" --text --text-output \"\$JSON.txt\" --metrics=off .")"
  check "the old command line is red" red "exited with code 2"

  scan unparsed
  check "a file that cannot be parsed does not make it red" green 0
  check "  ...and is counted" says "At least 1 file(s) could not be parsed"

  # Names semgrep does not skip by itself, or this would prove nothing.
  scan excluded SEMGREP_EXCLUDE="generated, legacy"
  check "excluded folders are not scanned" green 0
  check "  ...and are named" says "generated, legacy"

  scan warning SEMGREP_EXTRA_RULESETS="$WORK/extra-rules.yml"
  check "an extra ruleset is used" green 2
  scan warning SEMGREP_EXTRA_RULESETS=" $WORK/extra-rules.yml , "
  check "  ...also with spaces around it" green 2

  # With a 1 MB memory limit the real semgrep gives up on a large file, not on a
  # small one. The large one is made here so that it is not kept in the repo.
  lowmemory="$(stub lowmemory "exec '$REAL' \"\$@\" --max-memory 1")"
  mkdir "$WORK/large" "$WORK/mixed"
  for _ in $(seq 20000); do echo "sample_info(1)"; done > "$WORK/large/big.py"
  cp "$WORK/large/big.py" "$WORK/clean/a.py" "$WORK/mixed/"
  scan large "$lowmemory"
  check "real semgrep giving up on every file is red" red "not or only partly scanned: every file"
  scan mixed "$lowmemory"
  check "real semgrep giving up on one of two files is green" green 0
  check "  ...and says which" says '`big.py`'
fi

echo ""
echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
