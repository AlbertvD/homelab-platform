#!/usr/bin/env bash
# Eval: Destructive Operation Check
# Scans diffs for dangerous patterns that could destroy data or services.
# Fails loudly — never silently.

source "$(dirname "$0")/lib/common.sh"

eval_header "Destructive Operation Check"

cannot() { eval_fail "could not check: $1"; eval_exit; }

# Staged changes. Nothing staged: HEAD against BASE_SHA (the push's old tip) if it is a commit here, else the first parent.
RANGE=(--cached)
if git diff --cached --quiet 2>/dev/null; then
  git cat-file -e "${BASE_SHA:-}^{commit}" 2>/dev/null || BASE_SHA="HEAD^1"
  RANGE=("$BASE_SHA" HEAD)
fi
READ=(--diff-filter=ACMR --text --no-ext-diff --no-textconv -- '*.sql' '*.sh' '*.yml' '*.yaml' '*Dockerfile*' '*Makefile' '*package.json')
FILES=$(git diff "${RANGE[@]}" --name-only "${READ[@]}") && DIFF=$(git diff "${RANGE[@]}" "${READ[@]}") || cannot "git diff failed"
# Not checked: comment-only lines, and lines carrying 'destructive-ok: <reason>'.
ADDED_LINES=$(grep '^+' <<<"$DIFF" | grep -v '^+++' | grep -vE '^\+[[:space:]]*(#|--)|destructive-ok:[[:space:]]*[^[:space:]]' || true)
echo "  read $(grep -c . <<<"$FILES" || true) files, $(grep -c . <<<"$ADDED_LINES" || true) added lines to check"

check_pattern() {
  local pattern="$1"
  local reason="$2"
  local matches
  matches=$(echo "$ADDED_LINES" | grep -in "$pattern" 2>/dev/null || true)
  if [ -n "$matches" ]; then
    eval_fail "$reason"
    echo "  Pattern: $pattern"
    head -3 <<<"$matches" | sed 's/^/    /'
  fi
}

check_pattern_e() {
  local pattern="$1"
  local reason="$2"
  local matches
  matches=$(echo "$ADDED_LINES" | grep -inE "$pattern" 2>/dev/null || true)
  if [ -n "$matches" ]; then
    eval_fail "$reason"
    echo "  Pattern: $pattern"
    head -3 <<<"$matches" | sed 's/^/    /'
  fi
}

check_pattern_e '(^|[^a-z])rm[[:space:]]+((-[a-z]+|--[a-z-]+)[[:space:]]+)+/\*?([[:space:]"'\'';&|)]|$)' "Recursive force delete from root — catastrophic data loss"
check_pattern "DROP TABLE" "SQL table drop — irreversible data loss"
check_pattern "DROP DATABASE" "SQL database drop — irreversible data loss"
check_pattern "TRUNCATE TABLE" "SQL table truncate — all data lost"
check_pattern "^+[[:space:]]*TRUNCATE [a-zA-Z]" "SQL table truncate (bare form) — all data lost"
check_pattern "docker system prune -a" "Docker full prune — removes all unused images/volumes"
check_pattern "docker volume rm" "Docker volume removal — persistent data lost"
check_pattern "docker volume prune" "Docker volume prune — unused volumes deleted"
check_pattern "podman system prune -a" "Podman full prune — removes all unused images/volumes"
check_pattern "podman system reset" "Podman system reset — removes all images, containers and volumes"
check_pattern "podman volume rm" "Podman volume removal — persistent data lost"
check_pattern "podman volume prune" "Podman volume prune — unused volumes deleted"
# compose down with -v / --volumes (docker compose, docker-compose, podman compose, podman-compose): removes named volumes
check_pattern_e '(docker|podman)([[:space:]]+|-)compose[[:space:]]([^;&|]*[[:space:]])?down[[:space:]]([^;&|]*[[:space:]])?(-[a-z]*v[a-z]*|--volumes)([[:space:];\&|)"'\'']|$)' "compose down -v/--volumes — named volumes (data) deleted"
check_pattern_e "git push.*(main|master).*--force" "Force push to main/master — rewrites protected branch history"
# Note: tag force-pushes (git push origin v1 --force) are intentionally allowed —
# homelab-platform uses a floating v1 tag. Only main/master force-pushes are blocked.
check_pattern "mkfs\." "Filesystem format — destroys all data on device"
check_pattern "dd if=.*of=/dev" "Raw disk write — overwrites device data"

if [ "$EVAL_FAILED" -eq 0 ]; then
  eval_pass "No destructive operations detected"
else
  echo "  A reviewed line passes with 'destructive-ok: <reason>' in a comment on the same line."
fi

eval_exit
