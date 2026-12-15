#!/usr/bin/env bash
# Self-tests for the local half of the gate (T11b-1): policy.sh, --policy-dir, C1 allowlist and rules,
# C5 self-rewrite, decide.py, run.sh, update-tools.sh. Real scripts on fixture repos in a temp dir.
# Needs network (pinned tool downloads).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"
source "$HERE/lib/testlib.sh"
export CHECKS_TOOLS_DIR="$T/tools"
GL=$(bash "$CHECKS/fetch-tool.sh" gitleaks "$T/tools") || { echo "cannot fetch gitleaks"; exit 2; }
TOKEN="ghp_$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 36)"

# ---- fixture: a bare origin with main, a clone with origin/HEAD set -----------------------------------
mkgate() {  # mkgate <name> -> clone at $T/<name>, origin $T/<name>-origin.git; main has CFG_ALL and one clean file
  local n="$1" o="$T/$1-origin.git" w="$T/$1"
  rm -rf "$o" "$w"; git init -q --bare -b main "$o"
  local s="$T/$1-seed"; rm -rf "$s"; mkdir -p "$s"; git -C "$s" init -q -b main
  git -C "$s" config user.email t@example.invalid; git -C "$s" config user.name t
  cfg "$s" "$CFG_ALL"; echo hello > "$s/a.txt"; mkdir -p "$s/supabase/migrations"; echo "select 1;" > "$s/supabase/migrations/1.sql"
  commit "$s" "main one"; git -C "$s" remote add origin "$o"; git -C "$s" push -q origin main
  git clone -q "$o" "$w"; git -C "$w" config user.email t@example.invalid; git -C "$w" config user.name t
  echo "$w"
}
event() {  # event <file> <json>
  printf '%s\n' "$2" > "$1"; }

echo "== policy.sh (items a, k)"
g=$(mkgate p1); main_tip=$(git_ "$g" rev-parse origin/main)
git_ "$g" checkout -q -b feature; cfg "$g" "$CFG_SECRETS_OFF"; commit "$g" "feature turns secrets off"; feat_tip=$(git_ "$g" rev-parse HEAD)
dflt='"repository":{"default_branch":"main"}'
event "$T/ev-push-main.json"    "{\"ref\":\"refs/heads/main\",\"before\":\"0\",\"after\":\"$feat_tip\",$dflt}"
event "$T/ev-push-feature.json" "{\"ref\":\"refs/heads/feature\",\"before\":\"0\",\"after\":\"$feat_tip\",$dflt}"
event "$T/ev-pr-main.json"      "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$main_tip\"},\"head\":{\"sha\":\"$feat_tip\"}},$dflt}"
event "$T/ev-pr-other.json"     "{\"pull_request\":{\"base\":{\"ref\":\"release\",\"sha\":\"$feat_tip\"},\"head\":{\"sha\":\"$feat_tip\"}},$dflt}"
event "$T/ev-dispatch.json"     "{\"ref\":\"refs/heads/feature\",\"inputs\":{},\"workflow\":\".github/workflows/x.yml\",$dflt}"
event "$T/ev-schedule.json"     "{\"schedule\":\"0 3 * * *\",$dflt}"
event "$T/ev-nodefault.json"    "{\"ref\":\"refs/heads/main\",\"after\":\"$feat_tip\"}"
psha() { bash "$CHECKS/policy.sh" "$@" 2>/dev/null | awk '{print $1}'; }
chk_sha() { local name="$1" want="$2"; shift 2; local got; got=$(psha "$@"); [ "$got" = "$want" ] && ok "$name" || bad "$name (want $want, got '${got:-nothing}')"; }
chk_sha "push to the default branch -> the pushed sha" "$feat_tip" "$g" --event-file "$T/ev-push-main.json"
chk_sha "PR into the default branch -> base.sha" "$main_tip" "$g" --event-file "$T/ev-pr-main.json"
chk_sha "push to a feature branch -> default branch tip (not the branch)" "$main_tip" "$g" --event-file "$T/ev-push-feature.json"
chk_sha "PR into a non-default base -> default branch tip" "$main_tip" "$g" --event-file "$T/ev-pr-other.json"
chk_sha "workflow_dispatch -> default branch tip" "$main_tip" "$g" --event-file "$T/ev-dispatch.json"
chk_sha "schedule -> default branch tip" "$main_tip" "$g" --event-file "$T/ev-schedule.json"
chk_sha "local run (no event) -> default branch tip from origin/HEAD" "$main_tip" "$g"
run_expect "event without repository.default_branch -> 2" 2 "default branch" bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-nodefault.json"
d=$(mkrepo p-noorigin); cfg "$d" "$CFG_ALL"; commit "$d"
run_expect "local run with no origin/HEAD -> 2, never a guess" 2 "default branch" bash "$CHECKS/policy.sh" "$d"
run_expect "unknown pushed sha -> 2" 2 "not in this repo|cannot" bash "$CHECKS/policy.sh" "$g" --event-file <(printf '{"ref":"refs/heads/main","after":"%040d",%s}' 1 "$dflt")
chk_sha "--policy-ref overrides locally" "$feat_tip" "$g" --policy-ref "$feat_tip"
run_expect "--policy-ref is refused in CI -> 2" 2 "policy-ref" env GITHUB_ACTIONS=true bash "$CHECKS/policy.sh" "$g" --policy-ref "$feat_tip"
out=$(bash "$CHECKS/policy.sh" "$g" 2>&1 >/dev/null); printf '%s' "$out" | grep -q "policy: $main_tip" && printf '%s' "$out" | grep -qi "origin last fetched" && ok "prints the policy sha and when origin was last fetched" || { bad "policy line"; echo "$out"; }

echo "== policy.sh extracts only the policy files"
g=$(mkgate p2); printf '# why\nabc\n' > "$g/.gitleaksignore"; printf '[allowlist]\npaths=[".*"]\n' > "$g/.gitleaks.toml"; mkdir -p "$g/platform-old-cases" "$g/src"
printf 'x\t1\twhy\tdrop table t\n' > "$g/platform-old-cases/destructive.txt"; echo code > "$g/src/app.ts"; commit "$g" "policy files"; git_ "$g" push -q origin main; git_ "$g" fetch -q
read -r sha dir < <(bash "$CHECKS/policy.sh" "$g" 2>/dev/null)
{ [ -f "$dir/platform.config.json" ] && [ -f "$dir/.gitleaksignore" ] && [ -f "$dir/platform-old-cases/destructive.txt" ]; } && ok "config, .gitleaksignore and platform-old-cases are extracted" || bad "extraction of the three policy paths"
{ [ ! -e "$dir/.gitleaks.toml" ] && [ ! -e "$dir/src" ] && [ ! -e "$dir/a.txt" ]; } && ok "nothing else is extracted" || bad "extra files extracted: $(ls -A "$dir")"
git_ "$g" rm -q .gitleaksignore; commit "$g" rm; git_ "$g" push -q origin main; git_ "$g" fetch -q
read -r sha dir < <(bash "$CHECKS/policy.sh" "$g" 2>/dev/null); [ ! -e "$dir/.gitleaksignore" ] && [ -f "$dir/platform.config.json" ] && ok "a path missing from the policy commit is simply absent" || bad "missing path"
ln -s /etc/passwd "$g/.gitleaksignore"; commit "$g" "symlink as policy file"; git_ "$g" push -q origin main; git_ "$g" fetch -q
run_expect "a symlink among the policy files -> 2" 2 "symlink" bash "$CHECKS/policy.sh" "$g"

echo "== a branch cannot weaken its own checks (items a, b)"
g=$(mkgate p3); git_ "$g" checkout -q -b feature; echo "token = $TOKEN" > "$g/leak.txt"; cfg "$g" "$CFG_SECRETS_OFF"; commit "$g" "feature: leak and off"
feat_tip=$(git_ "$g" rev-parse HEAD)
event "$T/ev-p3.json" "{\"ref\":\"refs/heads/feature\",\"after\":\"$feat_tip\",$dflt}"
read -r _ pol < <(bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-p3.json" 2>/dev/null)
run_expect "push to a feature branch whose own config says off: C1 still runs and finds the token -> 1" 1 "secrets found" bash "$CHECKS/secrets.sh" "$g" --policy-dir "$pol"
event "$T/ev-p3b.json" "{\"pull_request\":{\"base\":{\"ref\":\"release\",\"sha\":\"$feat_tip\"},\"head\":{\"sha\":\"$feat_tip\"}},$dflt}"
read -r _ pol < <(bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-p3b.json" 2>/dev/null)
run_expect "PR into a non-default base that says off: C1 still runs -> 1" 1 "secrets found" bash "$CHECKS/secrets.sh" "$g" --policy-dir "$pol"
run_expect "without --policy-dir the repo's own config is used (local default): off -> skipped" 0 "SKIPPED" bash "$CHECKS/secrets.sh" "$g"
# fingerprint with a reason in the branch root: policy has none -> still 1
fp=$(cd "$g" && "$GL" git . --config "$CHECKS/gitleaks-default.toml" --log-opts HEAD --exit-code 0 --no-banner --report-format json --report-path "$T/p3.json" >/dev/null 2>&1; python3 -I -c 'import json;print(" ".join(sorted({f["Fingerprint"] for f in json.load(open("'"$T"'/p3.json"))})))')
: > "$g/.gitleaksignore"; for f in $fp; do printf '# branch says this is fine\n%s\n' "$f" >> "$g/.gitleaksignore"; done; cfg "$g" "$CFG_ALL"; commit "$g" "branch lists its own fingerprints"
pol=$(mkpol p3 "$CFG_ALL")
run_expect "6-1: branch root .gitleaksignore has the fingerprints WITH reasons, policy has none -> 1" 1 "secrets found" bash "$CHECKS/secrets.sh" "$g" --policy-dir "$pol"
cp "$g/.gitleaksignore" "$pol/.gitleaksignore"
run_expect "control: the same list in the policy dir -> 0" 0 "PASS" bash "$CHECKS/secrets.sh" "$g" --policy-dir "$pol"
# C2: a branch adds its own old case / marker-free destructive statement
g=$(mkgate p4); echo "drop table t;" > "$g/supabase/migrations/2.sql"; mkdir -p "$g/platform-old-cases"
printf 'supabase/migrations/2.sql\t1\tbranch says fine\tdrop table t\n' > "$g/platform-old-cases/destructive.txt"; commit "$g"
pol=$(mkpol p4 "$CFG_ALL")
run_expect "C2: old case only on the branch -> 1" 1 "drop-table" bash "$CHECKS/destructive.sh" "$g" --policy-dir "$pol"
cfg "$g" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"off","reason":"branch"},"build":{"mode":"off","reason":"x"}}}'; commit "$g"
run_expect "C2: branch config says off, policy says enforce -> 1" 1 "drop-table" bash "$CHECKS/destructive.sh" "$g" --policy-dir "$pol"
run_expect "no --policy-dir and bad --policy-dir path -> 2" 2 "policy" bash "$CHECKS/destructive.sh" "$g" --policy-dir "$T/nonexistent"
run_expect "policy dir without config -> 2" 2 "platform.config.json" bash "$CHECKS/destructive.sh" "$g" --policy-dir "$T"


echo "== C1 allowlist from the policy config (item c, l)"
rand() { LC_ALL=C tr -dc "$2" </dev/urandom | head -c "$1"; }
cfg_allow() {  # cfg_allow '<allow-json-array with @C1@ @C2@ @H@ @HU@ @G@ placeholders>' -> config JSON text
  local a="$1"; a="${a//@C1@/${C1:-}}"; a="${a//@C2@/${C2:-}}"; a="${a//@H@/$H40}"; a="${a//@HU@/$H40U}"; a="${a//@G@/$GGG}"
  printf '{"version":1,"checks":{"secrets":{"mode":"enforce","allow":%s},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}' "$a"; }
VC() { python3 -I "$CHECKS/validate-config.py" "$@"; }
# a repo with a token in commit 1 and another token in commit 2
d=$(mkrepo a1); cfg "$d" "$CFG_ALL"; T1="ghp_$(rand 36 'A-Za-z0-9')"; T2="ghp_$(rand 36 'A-Za-z0-9')"
echo "token = $T1" > "$d/one.txt"; commit "$d" one; C1=$(git_ "$d" rev-parse HEAD)
echo "token = $T2" > "$d/two.txt"; commit "$d" two; C2=$(git_ "$d" rev-parse HEAD)
H40="$C1"; H40U=$(printf '%s' "$H40" | tr a-f A-F); GGG=$(printf 'g%.0s' $(seq 40))
BOTH='"github-pat","generic-api-key"'
pol=$(mkpol a1 "$(cfg_allow '[{"reason":"fixture","rules":["github-pat","generic-api-key"],"commits":["@C1@"]}]')")
grep -q "$C1" "$pol/platform.config.json" || bad "fixture config lacks the commit id"
run_expect "a valid entry hides its commit and rules; the token in the other commit is still found -> 1" 1 "two.txt" bash "$CHECKS/secrets.sh" "$d" --policy-dir "$pol"
out=$(bash "$CHECKS/secrets.sh" "$d" --policy-dir "$pol" 2>&1); printf '%s' "$out" | grep -q 'one.txt' && bad "the allowed commit's file still reported" || ok "the allowed commit's finding is hidden"
pol=$(mkpol a1b "$(cfg_allow '[{"reason":"fixture","rules":["github-pat","generic-api-key"],"commits":["@C1@","@C2@"]}]')")
run_expect "entry listing both commits -> 0" 0 "PASS" bash "$CHECKS/secrets.sh" "$d" --policy-dir "$pol"
pol=$(mkpol a1c "$(cfg_allow '[{"reason":"fixture","rules":["github-pat"],"commits":["@C1@","@C2@"]}]')")
run_expect "entry for one rule only: the other rule on the same line is still found -> 1" 1 "generic-api-key" bash "$CHECKS/secrets.sh" "$d" --policy-dir "$pol"
# a branch's own allow is not read
cfg "$d" "$(cfg_allow '[{"reason":"branch","rules":["github-pat","generic-api-key"],"commits":["@C1@","@C2@"]}]')"; commit "$d" "own allow"
pol=$(mkpol a1d "$CFG_ALL")
run_expect "an allow entry only on the branch is not obeyed (policy has none) -> 1" 1 "secrets found" bash "$CHECKS/secrets.sh" "$d" --policy-dir "$pol"
# wrong shapes -> 2 (validator and the check); each must name the allow list in its message
shape() {  # shape <name> <allow-json> [pattern]
  local d2; d2=$(mkrepo "a2-$RANDOM"); cfg "$d2" "$(cfg_allow "$2")"; echo hi > "$d2/a"; commit "$d2"
  grep -q '"allow"' "$d2/platform.config.json" || bad "shape fixture lacks allow: $1"
  run_expect "allow shape: $1 -> 2" 2 "${3:-checks.secrets.allow}" bash "$CHECKS/secrets.sh" "$d2"; }
shape "extra key (condition)" '[{"reason":"r","rules":["github-pat"],"commits":["@H@"],"condition":"AND"}]'
shape "extra key (paths)" '[{"reason":"r","rules":["github-pat"],"commits":["@H@"],"paths":[".*"]}]'
shape "extra key (regexes)" '[{"reason":"r","rules":["github-pat"],"commits":["@H@"],"regexes":[".*"]}]'
shape "missing reason" '[{"rules":["github-pat"],"commits":["@H@"]}]'
shape "empty reason" '[{"reason":" ","rules":["github-pat"],"commits":["@H@"]}]'
shape "missing rules" '[{"reason":"r","commits":["@H@"]}]'
shape "empty rules" '[{"reason":"r","rules":[],"commits":["@H@"]}]'
shape "missing commits" '[{"reason":"r","rules":["github-pat"]}]'
shape "empty commits" '[{"reason":"r","rules":["github-pat"],"commits":[]}]'
shape "short commit id" '[{"reason":"r","rules":["github-pat"],"commits":["abc123"]}]'
shape "upper-case commit id" '[{"reason":"r","rules":["github-pat"],"commits":["@HU@"]}]'
shape "non-hex commit id" '[{"reason":"r","rules":["github-pat"],"commits":["@G@"]}]'
shape "commit id not a string" '[{"reason":"r","rules":["github-pat"],"commits":[1]}]'
shape "rule id with a quote" '[{"reason":"r","rules":["a\"b"],"commits":["@H@"]}]'
shape "rule id with a newline" '[{"reason":"r","rules":["a\nb"],"commits":["@H@"]}]'
shape "rule id with a space" '[{"reason":"r","rules":["a b"],"commits":["@H@"]}]'
shape "allow is not a list" '{"reason":"r"}'
shape "entry is not an object" '["github-pat"]'
shape "rule id that does not exist in the rule set" '[{"reason":"r","rules":["no-such-rule"],"commits":["@H@"]}]' "no-such-rule"
shape "duplicate key in an entry" '[{"reason":"r","reason":"s","rules":["github-pat"],"commits":["@H@"]}]' "duplicate"
# the reason never reaches the TOML (V7-4): a reason that tries to close the string and add a rule
python3 -I -c 'import json,sys
evil="\"]\n[[rules]]\nid = \"evil\"\nregex = \".*\"\n"
json.dump({"version":1,"checks":{"secrets":{"mode":"enforce","allow":[{"reason":evil,"rules":["github-pat"],"commits":[sys.argv[2]]}]},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}},open(sys.argv[1]+"/platform.config.json","w"))' "$(mkdir -p "$T/pol-evil" && echo "$T/pol-evil")" "$H40"
base_rules=$(grep -c '^\[\[rules\]\]' "$CHECKS/gitleaks-default.toml")
VC "$T/pol-evil" --check secrets --json >"$T/evil-cfg.json" 2>&1; rc=$?
[ $rc -eq 0 ] && ok "a reason with quotes, brackets and newlines is a valid reason" || { bad "evil reason rejected (rc=$rc)"; cat "$T/evil-cfg.json"; }
python3 -I "$CHECKS/gl-config.py" "$CHECKS/gitleaks-default.toml" "$T/evil-cfg.json" >"$T/evil.toml" 2>&1
[ "$(grep -c '^\[\[rules\]\]' "$T/evil.toml")" = "$base_rules" ] && ! grep -q evil "$T/evil.toml" && ok "gl-config.py: the reason is not written to the gitleaks TOML (rule count unchanged, no 'evil')" || { bad "gl-config.py output carries the reason"; tail -8 "$T/evil.toml"; }
[ "$(grep -c '^\[\[allowlists\]\]' "$T/evil.toml")" = 1 ] && grep -q "$H40" "$T/evil.toml" && ok "gl-config.py writes exactly the one allowlist entry" || bad "gl-config.py allowlist entry"

echo "== C1 extra rules (item d)"
RULE_FIXT() {  # RULE_FIXT <name> <expected-rule-id or NONE> <line>
  local d3; d3=$(mkrepo "r-$1"); cfg "$d3" "$CFG_ALL"; printf '%s\n' "$3" > "$d3/f.txt"; commit "$d3"
  if [ "$2" = NONE ]; then run_expect "near-miss not found: $1" 0 "PASS" bash "$CHECKS/secrets.sh" "$d3"
  else run_expect "found: $1 -> rule $2" 1 "rule=$2" bash "$CHECKS/secrets.sh" "$d3"; fi; }
A36=$(rand 36 'A-Za-z0-9'); A24D="a1$(rand 22 'A-Za-z')"; 
RULE_FIXT whsec platform-stripe-webhook-secret "x = \"whsec""_$(rand 24 'A-Za-z0-9')\""
RULE_FIXT whsec-short NONE "x = \"whsec""_abc\""
RULE_FIXT sb-secret platform-supabase-secret-key "x = \"sb_secret""_$(rand 30 'A-Za-z0-9_-')\""
RULE_FIXT sb-secret-short NONE "x = \"sb_secret""_abc\""
RULE_FIXT sbp platform-supabase-access-token "x = \"sbp""_$(rand 40 'a-f0-9')\""
RULE_FIXT sbp-short NONE "x = \"sbp""_abc123\""
RULE_FIXT resend platform-resend-api-key "x = \"re""_$(rand 3 '0-9')$(rand 29 'A-Za-z')\""
RULE_FIXT resend-identifier NONE "const x = re_computeEverythingAgain;"
RULE_FIXT resend-identifier-2 NONE "import { re_resolveEverythingAgainAndAgain } from './x';"
RULE_FIXT resend-short NONE "x = \"re""_abc123\""
RULE_FIXT resend-inside-word NONE "x = \"are""_$(rand 3 '0-9')$(rand 29 'A-Za-z')\""
RULE_FIXT dburl platform-database-url-password "DATABASE_URL=postgres""://app:$(rand 16 'A-Za-z0-9')@db.internal:5432/app"
RULE_FIXT dburl-ql platform-database-url-password "DATABASE_URL=postgresql""://app:$(rand 16 'A-Za-z0-9')@db.internal/app"
RULE_FIXT dburl-var NONE 'DATABASE_URL=postgres://app:${DB_PASSWORD}@db.internal:5432/app'
RULE_FIXT dburl-placeholder NONE 'DATABASE_URL=postgres://app:<password>@db.internal:5432/app'
RULE_FIXT dburl-short NONE 'DATABASE_URL=postgres://app:pw@db.internal:5432/app'
RULE_FIXT dburl-nopass NONE 'DATABASE_URL=postgres://app@db.internal:5432/app'

summary "gate-local"
