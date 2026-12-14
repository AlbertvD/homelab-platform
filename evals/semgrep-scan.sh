#!/usr/bin/env bash
# Scan a whole folder with semgrep and report what was found.
#
# Fails when the scan did not run properly. Findings do not make it fail; the
# caller decides what to do with findings_count.
#
# Usage: semgrep-scan.sh [folder]
# Environment, all optional:
#   SEMGREP_CONFIG          ruleset or rules file (p/default)
#   SEMGREP_EXTRA_RULESETS  comma-separated, added to the above
#   SEMGREP_SEVERITY        lowest severity to report (WARNING)
#   SEMGREP_EXCLUDE         comma-separated paths to leave out
#   RESULTS_DIR             where the result files go (results)
#   GITHUB_OUTPUT, GITHUB_STEP_SUMMARY  set by GitHub Actions

source "$(dirname "$0")/lib/common.sh"

TARGET="${1:-.}"
CONFIG="${SEMGREP_CONFIG:-p/default}"
SEVERITY=$(printf '%s' "${SEMGREP_SEVERITY:-WARNING}" | tr '[:lower:]' '[:upper:]')
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
RESULTS_DIR="${RESULTS_DIR:-results}"

# Semgrep has two sets of names. An unknown one counts as highest.
RANK='def rank: {INFO: 1, LOW: 1, WARNING: 2, MEDIUM: 2, ERROR: 3, HIGH: 3, CRITICAL: 4}[ascii_upcase] // 5;'

not_properly() {
  printf '## Semgrep Results\n\n:x: The scan did not run properly: %s\n' "$1" >> "$SUMMARY"
  [[ -z "${GITHUB_ACTIONS:-}" ]] || echo "::error::The scan did not run properly: $1"
  eval_fail "The scan did not run properly: $1"
  eval_exit
}

eval_header "Semgrep"

case "$SEVERITY" in
  INFO | LOW) THRESHOLD=1 ;;
  WARNING | MEDIUM) THRESHOLD=2 ;;
  ERROR | HIGH) THRESHOLD=3 ;;
  CRITICAL) THRESHOLD=4 ;;
  *) not_properly "unknown severity '$SEVERITY'" ;;
esac

if [[ "$CONFIG" =~ [^a-zA-Z0-9_./:,\ -] ]]; then
  not_properly "the config input contains unsafe characters"
fi

mkdir -p "$RESULTS_DIR"
RESULTS_DIR=$(cd "$RESULTS_DIR" && pwd)
JSON="$RESULTS_DIR/semgrep.json"
# A file from an earlier run must not pass for the result of this one.
rm -f "$RESULTS_DIR"/semgrep.{json,sarif,txt}

# No --severity: semgrep's filter silently drops rules that use LOW, MEDIUM,
# HIGH or CRITICAL. The result is filtered below instead.
ARGS=(scan --config "$CONFIG"
  "--json-output=$JSON"
  "--sarif-output=$RESULTS_DIR/semgrep.sarif"
  "--text-output=$RESULTS_DIR/semgrep.txt"
  --metrics=off
  # The platform checkout inside the caller's workspace.
  --exclude .platform
)

# -d '' reads past newlines, which would otherwise drop the rest unseen.
IFS=',' read -ra EXTRA -d '' <<< "${SEMGREP_EXTRA_RULESETS:-}" || true
for ruleset in ${EXTRA[@]+"${EXTRA[@]}"}; do
  ruleset="${ruleset#"${ruleset%%[![:space:]]*}"}"
  ruleset="${ruleset%"${ruleset##*[![:space:]]}"}"
  [[ -n "$ruleset" ]] || continue
  # Skipping it would leave a green scan without rules that were asked for.
  [[ "$ruleset" =~ ^[a-zA-Z0-9/_.-]+$ ]] || not_properly "invalid extra ruleset '$ruleset'"
  ARGS+=(--config "$ruleset")
done

EXCLUDED=""
IFS=',' read -ra PATHS <<< "${SEMGREP_EXCLUDE:-}"
for path in ${PATHS[@]+"${PATHS[@]}"}; do
  path="${path# }"
  [[ -n "$path" ]] || continue
  ARGS+=(--exclude "$path")
  EXCLUDED+="${EXCLUDED:+, }$path"
done

cd "$TARGET" || not_properly "cannot enter $TARGET"
STATUS=0
# Its own report on stdout quotes the code; the list below does not.
semgrep "${ARGS[@]}" . > /dev/null || STATUS=$?

if [[ "$STATUS" -ne 0 && "$STATUS" -ne 1 ]]; then
  [[ ! -f "$JSON" ]] || jq -r '.errors[]? | .message' "$JSON" 2>/dev/null | head -20 || true
  not_properly "semgrep exited with code $STATUS"
fi
[[ -f "$JSON" ]] || not_properly "there is no result file"
jq -e '(.results | type == "array") and (.paths.scanned | type == "array")' "$JSON" > /dev/null 2>&1 ||
  not_properly "the result file is not a valid result"

# Semgrep can report an error and still exit 0.
if jq -e 'any(.errors[]?; .level == "error")' "$JSON" > /dev/null; then
  jq -r '.errors[] | select(.level == "error") | .message' "$JSON" | head -20
  not_properly "semgrep reported an error"
fi

SCANNED=$(jq '.paths.scanned | length' "$JSON")
[[ "$SCANNED" -gt 0 ]] || not_properly "0 files were scanned"

FILTERED="$RESULTS_DIR/reported.json"
jq --argjson min "$THRESHOLD" "$RANK"'
  [.results[] | select((.extra.severity // "" | rank) >= $min)]' "$JSON" > "$FILTERED"
COUNT=$(jq 'length' "$FILTERED")
BELOW=$(($(jq '.results | length' "$JSON") - COUNT))
PARSE='def parse_error: .type | if type == "array" then .[0] else . end
  | tostring | test("pars|syntax|lexical"; "i");'
# Semgrep does not report every file it failed to read, so this is a minimum.
UNPARSED=$(jq "$PARSE"'
  [.errors[]? | select(.path != null and parse_error) | .path] | unique | length' "$JSON")
# Any other error on a file (time, memory, unknown) means rules did not run on it.
GAVE_UP="$RESULTS_DIR/gave-up.json"
jq "$PARSE"'
  [.errors[]? | select(.path != null and (parse_error | not)) | .path] | unique' "$JSON" > "$GAVE_UP"
PARTLY=$(jq 'length' "$GAVE_UP")
if jq -e --slurpfile gave_up "$GAVE_UP" '(.paths.scanned - $gave_up[0]) == []' "$JSON" > /dev/null; then
  jq -r '.[] | "  not or only partly scanned: \(.)"' "$GAVE_UP"
  not_properly "not or only partly scanned: every file"
fi

if [[ "$COUNT" -eq 0 ]]; then
  HEADLINE="No findings in $SCANNED files"
else
  HEADLINE="$COUNT finding(s) in $SCANNED files"
fi
[[ "$PARTLY" -eq 0 ]] || HEADLINE+=", $PARTLY of them not or only partly scanned"
[[ "$BELOW" -eq 0 ]] || HEADLINE+=" ($BELOW below $SEVERITY not counted)"
# A .semgrepignore of the repo's own replaces semgrep's default list.
if [[ -f .semgrepignore ]]; then
  SKIPPED="what the repo's own .semgrepignore decides"
else
  SKIPPED="test folders and other folders semgrep skips by default (such as node_modules and vendor)"
fi
NOT_SCANNED="Not scanned: $SKIPPED, files over 1 MB and the excluded folders${EXCLUDED:+: $EXCLUDED}. Findings can be switched off in the code with nosemgrep."

{
  printf '## Semgrep Results\n\n%s.\n\n' "$HEADLINE"
  [[ "$UNPARSED" -eq 0 ]] || printf 'At least %s file(s) could not be parsed.\n\n' "$UNPARSED"
  printf '%s\n' "$NOT_SCANNED"
  if [[ "$PARTLY" -gt 0 ]]; then
    printf '\nNot or only partly scanned:\n\n'
    jq -r '.[] | "- `\(.)`"' "$GAVE_UP"
  fi
  if [[ "$COUNT" -gt 0 ]]; then
    printf '\n| Severity | Findings |\n|---|---|\n'
    jq -r 'group_by(.extra.severity)[] | "| \(.[0].extra.severity) | \(length) |"' "$FILTERED"
    printf '\n| Rule | Findings |\n|---|---|\n'
    jq -r 'group_by(.check_id) | sort_by(-length)[] | "| `\(.[0].check_id)` | \(length) |"' "$FILTERED"
  fi
} >> "$SUMMARY"

echo "findings_count=$COUNT" >> "$OUTPUT"

echo "$HEADLINE"
[[ "$UNPARSED" -eq 0 ]] || echo "At least $UNPARSED file(s) could not be parsed."
echo "$NOT_SCANNED"
jq -r '.[] | "  not or only partly scanned: \(.)"' "$GAVE_UP"
jq -r "$RANK"'
  sort_by([-(.extra.severity // "" | rank), .path, .start.line])[:200][]
  | "  \(.extra.severity)  \(.check_id)  \(.path):\(.start.line)"' "$FILTERED"
rm -f "$FILTERED" "$GAVE_UP"

eval_exit
