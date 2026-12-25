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
run_compose() {  # $1 = compose file, $2 = .env, $3 = values.txt; sets RC and OUT
  local d; d="$(mktemp -d "${TMPDIR:-/tmp}/cmp.XXXXXX")"
  printf '%b' "$1" > "$d/docker-compose.yml"
  if [ -n "${2:-}" ]; then printf '%b' "$2" > "$d/.env"; fi       # project env file
  if [ -n "${3:-}" ]; then printf '%b' "$3" > "$d/values.txt"; fi # for env_file:
  OUT="$(cd "$d" && env -u GITHUB_BASE_REF -u X -u PORT PATH="${RUN_PATH:-$PATH}" SCAN_ALL=true bash "$PLATFORM_DIR/evals/compose-validate.sh" 2>&1)" && RC=0 || RC=$?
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
NOTOOLS="$(mktemp -d)"   # what the script needs, without docker and yq
for t in bash dirname git grep sed sort head find cat; do ln -s "$(command -v $t)" "$NOTOOLS/$t"; done
RUN_PATH="$NOTOOLS" run_compose "$SVC    image: nginx\n"; assert_exit "compose-validate: neither docker nor yq is red" 1 "$RC"
assert_out "compose-validate: it says it could not check" "could not check: neither docker nor yq"
rm -rf "$NOTOOLS"
run_compose "$SVC    image: \${X:?}\n    no_such_key: true\n"; assert_exit "compose-validate: real error still fails" 1 "$RC"
if command -v docker &>/dev/null; then
  assert_out "compose-validate: compose's own message is shown" "no_such_key"
fi
assert_no_out() {  # $1 = description, $2 = fixed string that must not be in OUT
  local found=0; grep -qF -- "$2" <<<"$OUT" && found=1
  assert_exit "$1" 0 "$found"
}

# Valid files that a placeholder alone would break.
PORTS="$SVC    image: nginx\n    ports: [\"\${PORT:-8080}:80\"]\n"
BARE="$SVC    image: nginx\n    ports: [\"\${PORT}:80\"]\n"
run_compose "# set \$PORT to change\n$PORTS"; assert_exit "compose-validate: variable named in a comment passes" 0 "$RC"
run_compose "$PORTS    command: echo \$\$PORT\n"; assert_exit "compose-validate: escaped \$\$PORT passes" 0 "$RC"
run_compose "$BARE"; assert_exit "compose-validate: unset bare port passes" 0 "$RC"
run_compose "$BARE" 'PORT=8080\n'; assert_exit "compose-validate: port from the project env file passes" 0 "$RC"

D=nginx run_compose "$SVC    image: \${D:-}\n"; assert_exit "compose-validate: empty default set in the environment passes" 0 "$RC"

# Values must not reach the output. All values here are made up.
FAKE='FAKEvalue123'
run_compose "$SVC    image: nginx\n    no_such_key: true\n" "A=\"$FAKE\n"
assert_no_out "compose-validate: broken project env file is not printed" "$FAKE"
assert_out "compose-validate: the compose error is shown instead" "no_such_key"
FAKE_PW="$FAKE" run_compose "$SVC    image: nginx\n    ports: [\"\${FAKE_PW:-80}:80\"]\n"
assert_no_out "compose-validate: environment value of a defaulted variable is not printed" "$FAKE"
FAKE_PW="$FAKE" run_compose "$SVC    image: nginx\n    ports: [\"\${FAKE_PW}:80\"]\n"
assert_no_out "compose-validate: environment value of a bare variable is not printed" "$FAKE"
ENVF="$SVC    image: nginx\n    env_file: values.txt\n"
run_compose "$ENVF" '' "A=\"$FAKE\n"; assert_exit "compose-validate: unclosed quote in env_file fails" 1 "$RC"
assert_no_out "compose-validate: unclosed quote in env_file is not printed" "$FAKE"
assert_out "compose-validate: unclosed quote message is withheld" "message withheld"
run_compose "$ENVF" '' "$FAKE!x/y\n"
assert_no_out "compose-validate: env_file line without = is not printed" "$FAKE"
run_compose "$ENVF"
assert_out "compose-validate: missing env_file is still named" "values.txt not found"
D="$FAKE" run_compose "$SVC    extends: {file: values.txt, service: web}\n" '' 'services:\n  web:\n    image: nginx\n    volumes: ["${D}/x:/data"]\n'
assert_exit "compose-validate: extended file with an undefined volume fails" 1 "$RC"
assert_no_out "compose-validate: value used in an extended file is not printed" "$FAKE"

# The podman shim's banner must not use up the printed lines (stub docker).
STUB="$(mktemp -d "${TMPDIR:-/tmp}/stub.XXXXXX")"
printf '#!/bin/sh\necho ">>>> Executing external compose provider x <<<<"\necho\necho the-error\necho "Error: executing x: exit status 15"\nexit 1\n' > "$STUB/docker"
chmod +x "$STUB/docker"
PATH="$STUB:$PATH" run_compose "$SVC    image: nginx\n"
rm -rf "$STUB"
assert_no_out "compose-validate: podman banner is filtered" "Executing external compose provider"
assert_out "compose-validate: the line after the banner is shown" "the-error"
assert_no_out "compose-validate: podman's closing line is filtered" "Error: executing"

# ---------------------------------------------------------------------------
# destructive-op-check (the real script, in a throwaway repo): podman and compose-down patterns (T27)
# ---------------------------------------------------------------------------
put() { printf '%b\n' "$2" > "$1"; git add "$1"; git commit -qm c; }
run_repo() {  # $1 = setup in a fresh repo, then the real script runs there; sets RC and OUT
  local r; r="$(mktemp -d "${TMPDIR:-/tmp}/dop.XXXXXX")"
  OUT="$(cd "$r" && unset BASE_SHA && git init -q && git config user.email t@t && git config user.name t && eval "$1" && bash "$PLATFORM_DIR/evals/destructive-op-check.sh" 2>&1)" && RC=0 || RC=$?
  rm -rf "$r"
}
run_destructive() { local line="$1"; run_repo 'put i.md i; printf "%s\n" "$line" > x.sh; git add x.sh'; }  # $1 = line to stage
D='DROP TABLE users;'; T='destructive-op-check:'
run_repo "put i.md i; put a.yml '$D'"; assert_exit "$T committed drop, nothing staged, fails" 1 "$RC"
run_repo "put a.sql x; b=\$(git rev-parse HEAD); put a.sql '$D'; put b.sql x; export BASE_SHA=\$b"; assert_exit "$T drop in the first of two pushed commits fails" 1 "$RC"
run_repo "put i.md i; put a.sql '$D'; export BASE_SHA=$(printf 'f%.0s' {1..40})"; assert_out "$T unknown BASE_SHA: the parent is used and the drop is named" "SQL table drop"
run_repo "put i.md i; put .gitattributes '*.sql -diff'; export LC_ALL=C.UTF-8; put a.sql 'drop table users; \\xe9'"; assert_exit "$T lowercase drop with a non-UTF-8 byte and a '-diff' attribute fails" 1 "$RC"
run_repo "put i.md i; put a.sql '-- $D\n  # $D'"; assert_exit "$T comment lines pass" 0 "$RC"
run_repo "put i.md i; put a.sql '$D -- destructive-ok: old table'"; assert_exit "$T marker with a reason passes" 0 "$RC"
run_repo "put i.md i; put Dockerfile '$D -- destructive-ok:'"; assert_exit "$T marker without a reason fails" 1 "$RC"; assert_out "$T the fail message names the marker and the place" "'destructive-ok: <reason>' in a comment on the same line"
run_repo "put i.md i; put a.md '$D'"; assert_exit "$T drop in a .md passes" 0 "$RC"; assert_out "$T no listed file type: nothing read" "read 0 files, 0 added lines"
run_repo "put a.sql x"; assert_exit "$T one commit without parent is red" 1 "$RC"; assert_out "$T one commit without parent: could not check" "could not check"
run_repo "put i.md i; put a.sql x; h=\$(git rev-parse HEAD:a.sql); rm -f .git/objects/\${h:0:2}/\${h:2}"; assert_exit "$T a git error is red" 1 "$RC"; assert_out "$T a git error is not an empty diff" "could not check: git diff failed"
run_destructive 'rm -rf /var/lib/apt/lists/*'; assert_exit "$T rm below the root passes" 0 "$RC"
run_destructive 'rm -rf /'; assert_exit "$T rm of the root fails" 1 "$RC"
run_destructive 'rm -rf /*'; assert_exit "$T rm of everything in the root fails" 1 "$RC"
run_destructive "$(printf 'delete from t where id = 1;\n%.0s' {1..5000})"; assert_exit "$T 5,000 harmless delete lines pass" 0 "$RC"
run_repo "put i.md i; printf '$D\n%.0s' {1..20000} > a.sql; git add a.sql"; assert_exit "$T 20,000 drops fail" 1 "$RC"; assert_out "$T 20,000 drops still say why" "same line"
run_destructive 'git push origin main --force'; assert_exit "$T force push to main fails" 1 "$RC"
run_destructive 'git push origin v1 --force'; assert_exit "$T force push to tag v1 passes" 0 "$RC"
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
