#!/usr/bin/env bash
# Shared helpers for eval scripts
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

EXIT_PASS=0
EXIT_FAIL=1
EXIT_WARN=2

eval_pass() {
  echo -e "${GREEN}PASS${NC}: $1"
}

eval_fail() {
  echo -e "${RED}FAIL${NC}: $1"
  EVAL_FAILED=1
}

eval_warn() {
  echo -e "${YELLOW}WARN${NC}: $1"
}

eval_header() {
  echo ""
  echo -e "${YELLOW}--- $1 ---${NC}"
  echo ""
}

# Get changed files: against the PR's base branch, else $1, else BASE_SHA (the push's old tip) if it is a commit
# here, else HEAD~1. Fails when git cannot compare: an empty list would read as "nothing changed".
get_changed_files() {
  local base="${1:-}"
  if [ -z "$base" ]; then
    git cat-file -e "${BASE_SHA:-}^{commit}" 2>/dev/null && base="$BASE_SHA" || base="HEAD~1"
  fi
  if [ -n "${GITHUB_BASE_REF:-}" ]; then
    base="origin/${GITHUB_BASE_REF}"
  fi
  # quotePath=false: a quoted non-ASCII path would not match the caller's file pattern
  git -c core.quotePath=false diff --name-only --diff-filter=ACMR "$base"
}

EVAL_FAILED=0

eval_exit() {
  if [ "$EVAL_FAILED" -eq 1 ]; then
    echo ""
    echo -e "${RED}Eval failed. Fix the issues above before pushing.${NC}"
    exit $EXIT_FAIL
  fi
  echo ""
  echo -e "${GREEN}All checks passed.${NC}"
  exit $EXIT_PASS
}
