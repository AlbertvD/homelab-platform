#!/usr/bin/env bash
# Tests hooks/lessons-check.ts with the bun pinned in checks/tools.tsv.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
BUN=$(bash "$ROOT/checks/fetch-tool.sh" bun "$T/tools")
"$BUN" test "$ROOT/tests/platform/lessons-check.test.ts"
