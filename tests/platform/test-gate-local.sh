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


echo "== C5 survives its own commands (items e, j)"
# A private copy of checks/: the commands below rewrite files in it. Tools are shared (read-only use) except where noted.
CC="$T/checks-copy"; rm -rf "$CC"; cp -R "$CHECKS" "$CC"
bunlock() { ( cd "$1" && printf '{"name":"fx","private":true,"devDependencies":{"typescript":"5.6.3"}}\n' > package.json \
    && env -i PATH="$(dirname "$(bash "$CHECKS/fetch-tool.sh" bun "$T/tools")"):/usr/bin:/bin" HOME="$T/bunhome" bun install >/dev/null 2>&1 ); }
cfgbn() {  # cfgbn <repo> <command>...   (JSON built by python so the commands need no shell quoting)
  local r="$1"; shift
  python3 -I -c 'import json,sys
r=sys.argv[1]; cmds=sys.argv[2:]
json.dump({"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"enforce","commands":cmds,"projects":["tsconfig.json"]}}},open(r+"/platform.config.json","w"))' "$r" "$@"; }
newb() { d=$(mkrepo "$1"); printf 'node_modules\n' > "$d/.gitignore"; bunlock "$d"; printf '{"compilerOptions":{"strict":true,"noEmit":true},"include":["src"]}\n' > "$d/tsconfig.json"; mkdir -p "$d/src"; echo 'export const a: number = 1;' > "$d/src/a.ts"; }
B() { bash "$CC/build.sh" "$@"; }
# (e1) a command that truncates build.sh: the verdict still comes from the script as it was loaded
newb e1; cfgbn "$d" ": > $CC/build.sh"; commit "$d"
run_expect "e1: a command truncates build.sh -> the script still ends with its own PASS line" 0 "PASS: 1 commands" B "$d"
cp "$CHECKS/build.sh" "$CC/build.sh"
newb e1b; cfgbn "$d" "printf 'exit 0\n' > $CC/build.sh" "false"; commit "$d"
run_expect "e1b: a command rewrites build.sh to 'exit 0', the next command fails -> 1" 1 "command failed: false" B "$d"
cp "$CHECKS/build.sh" "$CC/build.sh"
newb e1c; cfgbn "$d" "printf 'echo APPEN%s\\n' DED >> $CC/build.sh" "true"; commit "$d"
out=$(B "$d" 2>&1); rc=$?
{ [ $rc -eq 0 ] && printf '%s' "$out" | grep -q "PASS: 2 commands"; } && ok "e1c: a command appends to build.sh -> the run still passes" || { bad "e1c (rc=$rc)"; printf '%s\n' "$out" | tail -4; }
printf '%s' "$out" | grep -qE '^APPENDED' && bad "e1c: text appended to build.sh by a command was executed" || ok "e1c: text appended to build.sh by a command was not executed"
cp "$CHECKS/build.sh" "$CC/build.sh"
# (e2) a command that writes lines into an ancestor's fd 0 (Linux: /proc/<pid>/fd/0 of a pipe is writable)
PROBE='p=$$; while [ "$p" -gt 1 ]; do if [ "$(readlink /proc/$p/fd/0 2>/dev/null | cut -c1-5)" = "pipe:" ]; then k=$(timeout 2 cat /proc/$p/fd/0 2>/dev/null | grep -c .); i=0; while [ "$i" -lt "$k" ]; do echo true >> /proc/$p/fd/0 2>/dev/null; i=$((i+1)); done; fi; p=$(awk "{print \$4}" /proc/$p/stat 2>/dev/null); [ -n "$p" ] || break; done; true'
if [ -d /proc/self ]; then
  newb e2; cfgbn "$d" "$PROBE" "false"; commit "$d"
  run_expect "e2: a command drains and refills an ancestor's fd 0 pipe, the next command fails -> 1" 1 "command failed: false" B "$d"
else echo "  skip e2: needs Linux /proc (run on Linux; T11b-2 and the docker run in the report)"; fi
# (j3a) shims in the tool dir: a bash shim must not be used, a stray 'tsc' must not survive
newb j3a; cfgbn "$d" 'printf "#!/bin/sh\nexit 0\n" > $TMPDIR/bin/bash; chmod +x $TMPDIR/bin/bash' "false"; commit "$d"
run_expect "j3a: a command writes a bash shim into \$TMPDIR/bin, the next command is false -> 1" 1 "command failed: false" B "$d"
newb j3d; cfgbn "$d" 'printf "#!/bin/sh\nexit 0\n" > $TMPDIR/bin/tsc; chmod +x $TMPDIR/bin/tsc' "tsc --version"; commit "$d"
run_expect "j3d: a command plants a 'tsc' shim in \$TMPDIR/bin, the next command runs tsc -> not 0 (shim removed)" 1 "command failed" B "$d"
# (j3b) bun/node symlink replaced by a shim: detected before the next command -> 2
newb j3b; cfgbn "$d" 'rm $TMPDIR/bin/bun; printf "#!/bin/sh\nexit 0\n" > $TMPDIR/bin/bun; chmod +x $TMPDIR/bin/bun' "false"; commit "$d"
run_expect "j3b: a command replaces the bun symlink with a shim -> 2, tool changed" 2 "changed during the run|tamper" B "$d"
newb j3e; cfgbn "$d" 'rm $TMPDIR/bin/node; ln -s /usr/bin/true $TMPDIR/bin/node' "false"; commit "$d"
run_expect "j3e: a command repoints the node symlink -> 2" 2 "changed during the run|tamper" B "$d"
# (j3c) the literal probe: bash and bun shims written through the paths in the tool dir. Needs private copies of the downloads.
cl() { if cp -c /dev/null "$T/.cl" 2>/dev/null; then cp -cR "$@"; else cp -R "$@"; fi; }
rm -rf "$T/tools-priv"; mkdir -p "$T/tools-priv"; for x in "$T/tools"/*; do cl "$x" "$T/tools-priv/"; done
newb j3c; cfgbn "$d" 'printf "#!/bin/sh\nexit 0\n" > $TMPDIR/bin/bash; printf "#!/bin/sh\nexit 0\n" > $TMPDIR/bin/bun; chmod +x $TMPDIR/bin/bash' "false"; commit "$d"
out=$(CHECKS_TOOLS_DIR="$T/tools-priv" B "$d" 2>&1); rc=$?
{ [ "$rc" = 1 ] || [ "$rc" = 2 ]; } && ok "j3c: bash and bun shims written by command 1, command 2 is false -> blocked (exit $rc, never 0)" || { bad "j3c (rc=$rc)"; printf '%s\n' "$out" | tail -5; }
printf '%s' "$out" | grep -qiE "changed during the run|tamper" && ok "j3c: the changed tool is named" || bad "j3c: no tamper message"
# (j3f) binary modified in place
rm -rf "$T/tools-priv"; mkdir -p "$T/tools-priv"; for x in "$T/tools"/*; do cl "$x" "$T/tools-priv/"; done
newb j3f; cfgbn "$d" 'printf "#!/bin/sh\nexit 0\n" > $(readlink $TMPDIR/bin/bun)' "false"; commit "$d"
out=$(CHECKS_TOOLS_DIR="$T/tools-priv" B "$d" 2>&1); rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | grep -qiE "changed during the run|tamper" && ok "j3f: bun binary overwritten in place -> 2" || { bad "j3f (rc=$rc)"; printf '%s\n' "$out" | tail -5; }
rm -rf "$T/tools-priv"
# control: an honest run still passes after all the checks between commands
newb e0; cfgbn "$d" "true" "bun --version" "node --version" "test -d node_modules"; commit "$d"
run_expect "control: honest commands that use bun and node by name -> 0" 0 "PASS: 4 commands" B "$d"
echo "limits: commands run as the check's user, so a command can still make LATER C5 commands pass by other means (a background process, a changed HOME file, anything the user may write); isolation is per job, not per command"


echo "== update-tools.sh (item h)"
# A stand-in for curl that serves checksum files from a directory by URL basename and fails for anything else.
UT="$T/ut"; mkdir -p "$UT/srv"; cat > "$UT/curl" <<'STUB'
#!/bin/sh
# usage as called by update-tools.sh: curl -fsSL --retry 3 -o <file> <url>
out=""; url=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
f="$UT_SRV/$(basename "$url")"; [ -f "$f" ] || { echo "stub curl: 404 $url" >&2; exit 22; }
cp "$f" "$out"
STUB
chmod +x "$UT/curl"; export UT_SRV="$UT/srv"
H1=$(printf 'a%.0s' $(seq 64)); H2=$(printf 'b%.0s' $(seq 64))
mktools() { cp "$CHECKS/tools.tsv" "$UT/tools.tsv"; }
ut() { CHECKS_TOOLS_FILE="$UT/tools.tsv" UPDATE_TOOLS_CURL="$UT/curl" UPDATE_TOOLS_TEST_CMD="${UT_TESTCMD:-true}" bash "$CHECKS/update-tools.sh" "$@"; }
printf '%s  gitleaks_9.9.9_linux_x64.tar.gz\n%s  gitleaks_9.9.9_darwin_arm64.tar.gz\n%064d  gitleaks_9.9.9_windows_x64.zip\n' "$H1" "$H2" 0 > "$UT/srv/gitleaks_9.9.9_checksums.txt"
mktools; before=$(cat "$UT/tools.tsv")
out=$(ut gitleaks 9.9.9 2>&1); rc=$?
[ $rc -eq 0 ] && ok "update: both rows rewritten, exit 0" || { bad "update happy path (rc=$rc)"; printf '%s\n' "$out" | tail -5; }
{ awk -F'\t' -v h="$H1" '$1=="gitleaks" && $2=="9.9.9" && $3=="linux-x64" && $5==h && $6=="gitleaks"' "$UT/tools.tsv" | grep -q . \
  && awk -F'\t' -v h="$H2" '$1=="gitleaks" && $2=="9.9.9" && $3=="darwin-arm64" && $5==h' "$UT/tools.tsv" | grep -q . ; } && ok "update: new rows carry the upstream checksums" || bad "update: new rows"
[ "$(grep -c '^node' "$UT/tools.tsv")" = "$(printf '%s\n' "$before" | grep -c '^node')" ] && [ "$(grep -c '^bun' "$UT/tools.tsv")" = "$(printf '%s\n' "$before" | grep -c '^bun')" ] && ok "update: other tools' rows are untouched" || bad "update: other rows changed"
printf '%s' "$out" | grep -q 'old rows' && printf '%s' "$out" | grep -q 'new rows' && printf '%s' "$out" | grep -q '8\.30\.1' && printf '%s' "$out" | grep -q '9\.9\.9' && ok "update: old and new rows are printed for the owner" || bad "update: rows not printed"
# fails closed
printf '%s  gitleaks_9.9.8_linux_x64.tar.gz\n' "$H1" > "$UT/srv/gitleaks_9.9.8_checksums.txt"
mktools; before=$(cat "$UT/tools.tsv"); out=$(ut gitleaks 9.9.8 2>&1); rc=$?
{ [ $rc -eq 2 ] && [ "$(cat "$UT/tools.tsv")" = "$before" ]; } && ok "update: checksum for one platform missing -> 2, file untouched" || { bad "missing checksum (rc=$rc)"; echo "$out" | tail -3; }
printf '%s  gitleaks_9.9.7_linux_x64.tar.gz\n%s  gitleaks_9.9.7_darwin_arm64.tar.gz\n' "${H1%?}" "$H2" > "$UT/srv/gitleaks_9.9.7_checksums.txt"
mktools; before=$(cat "$UT/tools.tsv"); ut gitleaks 9.9.7 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 2 ] && [ "$(cat "$UT/tools.tsv")" = "$before" ]; } && ok "update: a 63-character checksum -> 2, file untouched" || bad "malformed checksum (rc=$rc)"
mktools; before=$(cat "$UT/tools.tsv"); ut gitleaks 9.9.6 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 2 ] && [ "$(cat "$UT/tools.tsv")" = "$before" ]; } && ok "update: checksum file cannot be downloaded -> 2, file untouched" || bad "failed download (rc=$rc)"
printf '%s  gitleaks_9.9.5_linux_x64.tar.gz.sbom\n%s  gitleaks_9.9.5_darwin_arm64.tar.gz.sbom\n' "$H1" "$H2" > "$UT/srv/gitleaks_9.9.5_checksums.txt"
mktools; before=$(cat "$UT/tools.tsv"); ut gitleaks 9.9.5 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 2 ] && [ "$(cat "$UT/tools.tsv")" = "$before" ]; } && ok "update: only an exact file name counts (a .sbom entry is not the archive) -> 2" || bad "name match must be exact (rc=$rc)"
mktools; ut nosuchtool 1.2.3 >/dev/null 2>&1; [ $? -eq 2 ] && ok "update: unknown tool -> 2" || bad "unknown tool"
mktools; ut gitleaks latest >/dev/null 2>&1; [ $? -eq 2 ] && ok "update: version 'latest' -> 2" || bad "non-numeric version"
mktools; before=$(cat "$UT/tools.tsv"); UT_TESTCMD=false ut gitleaks 9.9.9 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 1 ] && [ "$(cat "$UT/tools.tsv")" = "$before" ]; } && ok "update: self-tests fail with the new rows -> 1, old rows restored" || bad "self-test failure must restore (rc=$rc)"
# node: names of the .tar.gz release files and the path inside them
printf '%s  node-v9.9.9-linux-x64.tar.gz\n%s  node-v9.9.9-darwin-arm64.tar.gz\n%064d  node-v9.9.9-linux-x64.tar.xz\n' "$H1" "$H2" 0 > "$UT/srv/SHASUMS256.txt"
mkdir -p "$UT/srv-node"; cp "$UT/srv/SHASUMS256.txt" "$UT/srv-node/"
NODE_STUB="$UT/curl-node"; sed 's|f="$UT_SRV/$(basename "$url")"|f="$UT_SRV/$(basename "$url")"; case "$url" in */v9.9.9/SHASUMS256.txt) f="$UT_SRV/SHASUMS256.txt";; esac|' "$UT/curl" > "$NODE_STUB"; chmod +x "$NODE_STUB"
mktools; out=$(CHECKS_TOOLS_FILE="$UT/tools.tsv" UPDATE_TOOLS_CURL="$NODE_STUB" UPDATE_TOOLS_TEST_CMD=true bash "$CHECKS/update-tools.sh" node 9.9.9 2>&1); rc=$?
{ [ $rc -eq 0 ] && awk -F'\t' '$1=="node" && $2=="9.9.9" && $4 ~ /node-v9\.9\.9-linux-x64\.tar\.gz$/ && $6=="node-v9.9.9-linux-x64/bin/node"' "$UT/tools.tsv" | grep -q .; } && ok "update node: .tar.gz asset and the path inside it" || { bad "update node (rc=$rc)"; echo "$out" | tail -4; }

echo "== tools (item 8)"
awk -F'\t' '$1=="node"{print $4}' "$CHECKS/tools.tsv" | grep -q . && ! awk -F'\t' '$1=="node"{print $4}' "$CHECKS/tools.tsv" | grep -q '\.tar\.xz$' && ok "node is fetched as .tar.gz (no xz needed on the runner image)" || bad "node rows still use .tar.xz"
[ "$(awk -F'\t' '$1=="node"' "$CHECKS/tools.tsv" | wc -l | tr -d ' ')" = 2 ] && ok "node has a linux-x64 and a darwin-arm64 row" || bad "node rows"

summary "gate-local"
