# shellcheck shell=bash
# Helpers shared by the check self-tests. Sourced; sets T (temp dir), counters and CHECKS.
# R11: strip git variables and anything secret-looking from the test environment.
for v in $(env | cut -d= -f1 | grep -E '^GIT_|TOKEN|SECRET|PASSWORD|API_KEY|CREDENTIAL' || true); do unset "$v"; done
# v8.4: a test run inside GitHub Actions inherits GITHUB_* and CI; cases meant as local runs would take the CI path.
# Start clean; a case that needs CI sets these itself (env GITHUB_ACTIONS=true ...).
for v in $(env | cut -d= -f1 | grep -E '^GITHUB_|^CI$|^RUNNER_' || true); do unset "$v"; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAILN=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAILN=$((FAILN+1)); echo "  FAIL $1"; }
# run_expect <name> <want-rc> <grep-pattern or ""> <command...>   (pattern is matched against stdout+stderr)
run_expect() {
  local name="$1" want="$2" pat="$3" out rc; shift 3
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -ne "$want" ]; then bad "$name (want exit $want, got $rc)"; printf '%s\n' "$out" | tail -8 | sed 's/^/       /'
  elif [ -n "$pat" ] && ! printf '%s' "$out" | grep -qiE -- "$pat"; then bad "$name (exit ok, output lacks /$pat/)"; printf '%s\n' "$out" | tail -5 | sed 's/^/       /'
  else ok "$name"; fi
}
# expect <name> <rc> <script> <repo> [pattern] [extra args...]  (kept compatible with test-checks.sh)
expect() { local name="$1" want="$2" script="$3" repo="$4" pat="${5:-}"; shift 5 2>/dev/null || shift $#; run_expect "$name" "$want" "$pat" bash "$CHECKS/$script" "$repo" "$@"; }
git_() { git -C "$1" "${@:2}"; }
mkrepo() { local d="$T/$1"; rm -rf "$d"; mkdir -p "$d"
  git -C "$d" init -q -b main; git -C "$d" config user.email t@example.invalid; git -C "$d" config user.name t; echo "$d"; }
commit() { git -C "$1" add -A && git -C "$1" commit -q -m "${2:-c}"; }
cfg() { printf '%s\n' "$2" > "$1/platform.config.json"; }
export CFG_ALL='{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"no build here"}}}'
export CFG_SECRETS_OFF='{"version":1,"checks":{"secrets":{"mode":"off","reason":"branch turns it off"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"no build here"}}}'
mkpol() {  # mkpol <name> <config-json> -> a policy dir holding only the config
  local d="$T/pol-$1"; rm -rf "$d"; mkdir -p "$d"; printf '%s\n' "$2" > "$d/platform.config.json"; echo "$d"; }
summary() { echo; echo "$1: $PASS passed, $FAILN failed"; [ "$FAILN" -eq 0 ]; }
