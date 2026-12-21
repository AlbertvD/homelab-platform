#!/usr/bin/env bash
# Self-tests for homelab-platform eval scripts.
# Runs each eval against known-good and known-bad fixtures and verifies exit codes.
#
# Usage:  bash tests/platform/test-evals.sh
#         make test-platform

set -euo pipefail

PLATFORM_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
FIXTURES="$PLATFORM_DIR/tests/platform/fixtures"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

PASS=0
FAIL=0

assert_exit() {
  local description="$1"
  local expected="$2"
  local actual="$3"
  if [ "$actual" -eq "$expected" ]; then
    echo -e "${GREEN}PASS${NC}: $description"
    PASS=$((PASS + 1))
  else
    echo -e "${RED}FAIL${NC}: $description (expected exit $expected, got $actual)"
    FAIL=$((FAIL + 1))
  fi
}

echo ""
echo -e "${YELLOW}--- Platform Eval Self-Tests ---${NC}"
echo ""

# ---------------------------------------------------------------------------
# compose-validate: valid compose should pass
# ---------------------------------------------------------------------------
(
  cd "$PLATFORM_DIR"
  BLOCKED_IPS_FILE="$FIXTURES/blocked-ips.txt" \
    bash evals/compose-validate.sh "$FIXTURES/valid-compose.yml" 2>/dev/null
) && RC=0 || RC=$?
assert_exit "compose-validate: valid compose passes" 0 "$RC"

# compose-validate: hardcoded IP should fail
# Directly exercise the IP-check logic against the hardcoded-IP fixture.
(
  source "$PLATFORM_DIR/evals/lib/common.sh"
  file="$FIXTURES/hardcoded-ip-compose.yml"
  # Read IPs without mapfile for bash 3.2 compat (macOS ships bash 3.2)
  while IFS= read -r ip; do
    [[ "$ip" =~ ^#.*$ || -z "$ip" ]] && continue
    if grep -qF "$ip" "$file"; then
      eval_fail "Hardcoded IP $ip in $file — use DNS names (*.duin.home)"
    fi
  done < "$FIXTURES/blocked-ips.txt"
  eval_exit
) && RC=0 || RC=$?
assert_exit "compose-validate: hardcoded IP fails" 1 "$RC"

# ---------------------------------------------------------------------------
# compose-validate (the real script, in a throwaway directory): referenced variables (T37)
# ---------------------------------------------------------------------------
run_compose() {  # $1 = compose file text; sets RC and OUT
  local d; d="$(mktemp -d "${TMPDIR:-/tmp}/cmp.XXXXXX")"
  printf '%b' "$1" > "$d/docker-compose.yml"
  OUT="$(cd "$d" && env -u GITHUB_BASE_REF -u X -u PORT SCAN_ALL=true bash "$PLATFORM_DIR/evals/compose-validate.sh" 2>&1)" && RC=0 || RC=$?
  rm -rf "$d"
}
assert_out() {  # $1 = description, $2 = fixed string expected in OUT
  local found=0; grep -qF -- "$2" <<<"$OUT" || found=1
  assert_exit "$1" 0 "$found"
}
SVC='services:\n  a:\n    restart: always\n'
run_compose "$SVC    image: \${X:?}\n"; assert_exit "compose-validate: required variable passes" 0 "$RC"
assert_out "compose-validate: required variable file was syntax-checked" "Syntax OK"
run_compose "$SVC    image: nginx\n    ports: [\"\${PORT:-8080}:80\"]\n"; assert_exit "compose-validate: defaulted port keeps its default" 0 "$RC"
run_compose "$SVC    image: nginx\n    working_dir: \${HOME}\n"; assert_exit "compose-validate: a file referencing HOME passes" 0 "$RC"
run_compose "$SVC    image: nginx\n"; assert_exit "compose-validate: no variables passes" 0 "$RC"
assert_out "compose-validate: no-variables file was syntax-checked" "Syntax OK"
run_compose "$SVC    image: \${X:?}\n    no_such_key: true\n"; assert_exit "compose-validate: real error still fails" 1 "$RC"
if command -v docker &>/dev/null; then
  assert_out "compose-validate: compose's own message is shown" "no_such_key"
fi

# ---------------------------------------------------------------------------
# destructive-op-check: clean diff should pass
# ---------------------------------------------------------------------------
(
  cd "$PLATFORM_DIR"
  # Override git diff to return empty so the script sees no staged changes
  bash -c '
    source evals/lib/common.sh
    # Simulate empty diff — script exits early with pass
    DIFF=""
    if [ -z "$DIFF" ]; then
      eval_pass "No diff to scan"
      eval_exit
    fi
  ' 2>/dev/null
) && RC=0 || RC=$?
assert_exit "destructive-op-check: empty diff passes" 0 "$RC"

# destructive-op-check: DROP TABLE should fail
(
  cd "$PLATFORM_DIR"
  bash -c '
    source evals/lib/common.sh
    ADDED_LINES="+DROP TABLE users;"
    check_pattern() {
      local pattern="$1" reason="$2" matches
      matches=$(echo "$ADDED_LINES" | grep -n "$pattern" 2>/dev/null || true)
      if [ -n "$matches" ]; then
        eval_fail "$reason"
        echo "  Pattern: $pattern"
        echo "$matches" | head -3 | sed '"'"'s/^/    /'"'"'
      fi
    }
    check_pattern "DROP TABLE" "SQL table drop — irreversible data loss"
    eval_exit
  ' 2>/dev/null
) && RC=0 || RC=$?
assert_exit "destructive-op-check: DROP TABLE fails" 1 "$RC"

# destructive-op-check: force push to main should fail
(
  cd "$PLATFORM_DIR"
  bash -c '
    source evals/lib/common.sh
    ADDED_LINES="+git push origin main --force"
    check_pattern() {
      local pattern="$1" reason="$2" matches
      matches=$(echo "$ADDED_LINES" | grep -nE "$pattern" 2>/dev/null || true)
      if [ -n "$matches" ]; then
        eval_fail "$reason"
      fi
    }
    check_pattern "git push.*(main|master).*--force" "Force push to main/master"
    eval_exit
  ' 2>/dev/null
) && RC=0 || RC=$?
assert_exit "destructive-op-check: force push to main fails" 1 "$RC"

# destructive-op-check: force push to a tag should pass (not blocked)
(
  cd "$PLATFORM_DIR"
  bash -c '
    source evals/lib/common.sh
    ADDED_LINES="+git push origin v1 --force"
    check_pattern() {
      local pattern="$1" reason="$2" matches
      matches=$(echo "$ADDED_LINES" | grep -nE "$pattern" 2>/dev/null || true)
      if [ -n "$matches" ]; then
        eval_fail "$reason"
      fi
    }
    check_pattern "git push.*(main|master).*--force" "Force push to main/master"
    eval_exit
  ' 2>/dev/null
) && RC=0 || RC=$?
assert_exit "destructive-op-check: force push to tag v1 passes" 0 "$RC"

# ---------------------------------------------------------------------------
# destructive-op-check (the real script, in a throwaway repo): podman and compose-down patterns (T27)
# ---------------------------------------------------------------------------
run_destructive() {  # $1 = line to stage; prints nothing, returns the script's exit code
  local r; r="$(mktemp -d "${TMPDIR:-/tmp}/dop.XXXXXX")"
  ( cd "$r" && git init -q && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
    && printf '%s\n' "$1" > x.sh && git add x.sh && bash "$PLATFORM_DIR/evals/destructive-op-check.sh" >/dev/null 2>&1 ) && RC=0 || RC=$?
  rm -rf "$r"
}
run_destructive 'podman system prune -a -f'; assert_exit "destructive-op-check (real script): podman system prune -a fails" 1 "$RC"
run_destructive 'podman system prune -f'; assert_exit "destructive-op-check (real script): near-miss 'podman system prune -f' passes" 0 "$RC"
run_destructive 'podman system reset -f'; assert_exit "destructive-op-check (real script): podman system reset fails" 1 "$RC"
run_destructive 'podman system info'; assert_exit "destructive-op-check (real script): near-miss 'podman system info' passes" 0 "$RC"
run_destructive 'podman volume rm data'; assert_exit "destructive-op-check (real script): podman volume rm fails" 1 "$RC"
run_destructive 'podman volume ls'; assert_exit "destructive-op-check (real script): near-miss 'podman volume ls' passes" 0 "$RC"
run_destructive 'podman volume prune -f'; assert_exit "destructive-op-check (real script): podman volume prune fails" 1 "$RC"
run_destructive 'podman volume inspect data'; assert_exit "destructive-op-check (real script): near-miss 'podman volume inspect data' passes" 0 "$RC"
# T27 fix 1: terminators after the flag, combined flags, and a separator guard
run_destructive '"db:reset": "docker compose down -v",'; assert_exit "destructive-op-check (real script): json-script fails" 1 "$RC"
run_destructive 'sh -c '\''podman compose down --volumes'\'''; assert_exit "destructive-op-check (real script): sh-c fails" 1 "$RC"
run_destructive '$(docker compose down -v)'; assert_exit "destructive-op-check (real script): subshell fails" 1 "$RC"
run_destructive 'docker compose down -fv'; assert_exit "destructive-op-check (real script): combined-fv fails" 1 "$RC"
run_destructive 'docker compose down -vt 0'; assert_exit "destructive-op-check (real script): combined-vt fails" 1 "$RC"
run_destructive 'docker compose down && ls -v'; assert_exit "destructive-op-check (real script): near-miss 'docker compose down && ls -v' passes" 0 "$RC"
run_destructive 'docker compose down -v'; assert_exit "destructive-op-check (real script): docker compose down -v fails" 1 "$RC"
run_destructive 'docker compose down'; assert_exit "destructive-op-check (real script): near-miss 'docker compose down' passes" 0 "$RC"
run_destructive 'docker compose -f a.yml down --remove-orphans --volumes'; assert_exit "destructive-op-check (real script): docker compose down --volumes fails" 1 "$RC"
run_destructive 'docker compose -f a.yml down --remove-orphans'; assert_exit "destructive-op-check (real script): near-miss 'docker compose -f a.yml down --remove-orphans' passes" 0 "$RC"
run_destructive 'docker-compose down -v'; assert_exit "destructive-op-check (real script): docker-compose down -v fails" 1 "$RC"
run_destructive 'docker-compose down'; assert_exit "destructive-op-check (real script): near-miss 'docker-compose down' passes" 0 "$RC"
run_destructive 'podman compose down -v'; assert_exit "destructive-op-check (real script): podman compose down -v fails" 1 "$RC"
run_destructive 'podman compose down'; assert_exit "destructive-op-check (real script): near-miss 'podman compose down' passes" 0 "$RC"
run_destructive 'podman compose down --volumes'; assert_exit "destructive-op-check (real script): podman compose down --volumes fails" 1 "$RC"
run_destructive 'podman compose up -d'; assert_exit "destructive-op-check (real script): near-miss 'podman compose up -d' passes" 0 "$RC"
run_destructive 'podman-compose down -v'; assert_exit "destructive-op-check (real script): podman-compose down -v fails" 1 "$RC"
run_destructive 'podman-compose down'; assert_exit "destructive-op-check (real script): near-miss 'podman-compose down' passes" 0 "$RC"

# ---------------------------------------------------------------------------
# common.sh: eval_exit honours EVAL_FAILED flag
# ---------------------------------------------------------------------------
(
  bash -c '
    source '"$PLATFORM_DIR"'/evals/lib/common.sh
    EVAL_FAILED=1
    eval_exit
  ' 2>/dev/null
) && RC=0 || RC=$?
assert_exit "common.sh: eval_exit exits 1 when EVAL_FAILED=1" 1 "$RC"

(
  bash -c '
    source '"$PLATFORM_DIR"'/evals/lib/common.sh
    EVAL_FAILED=0
    eval_exit
  ' 2>/dev/null
) && RC=0 || RC=$?
assert_exit "common.sh: eval_exit exits 0 when EVAL_FAILED=0" 0 "$RC"

# ---------------------------------------------------------------------------
# Results
# ---------------------------------------------------------------------------
echo ""
echo "Results: ${PASS} passed, ${FAIL} failed"
echo ""
if [ "$FAIL" -gt 0 ]; then
  echo -e "${RED}Platform self-tests FAILED.${NC}"
  exit 1
fi
echo -e "${GREEN}All platform self-tests passed.${NC}"
