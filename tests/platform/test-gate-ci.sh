#!/usr/bin/env bash
# Self-tests for the CI half of the gate (T11b-2) that can run without GitHub: policy.sh --expect, --must-run,
# gate-config.sh (the config job's decide step), gate-run.sh (what each check job runs), summary.py (the
# top-of-summary), validate-config.py summary_paths. Real scripts on fixture repos in a temp dir. Needs network
# (pinned gitleaks download), like test-gate-local.sh.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"
source "$HERE/lib/testlib.sh"
export CHECKS_TOOLS_DIR="$T/tools"
bash "$CHECKS/fetch-tool.sh" gitleaks "$T/tools" >/dev/null || { echo "cannot fetch gitleaks"; exit 2; }
TOKEN="ghp_$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 36)"
dflt='"repository":{"default_branch":"main"}'
event() { printf '%s\n' "$2" > "$1"; }

mkgate() {  # mkgate <name> -> clone at $T/<name> with origin/main = one clean commit holding CFG_ALL
  local o="$T/$1-origin.git" w="$T/$1" s="$T/$1-seed"
  rm -rf "$o" "$w" "$s"; git init -q --bare -b main "$o"; mkdir -p "$s"; git -C "$s" init -q -b main
  git -C "$s" config user.email t@example.invalid; git -C "$s" config user.name t
  cfg "$s" "$CFG_ALL"; echo hello > "$s/a.txt"; mkdir -p "$s/supabase/migrations"; echo "select 1;" > "$s/supabase/migrations/1.sql"
  commit "$s" "main one"; git -C "$s" remote add origin "$o"; git -C "$s" push -q origin main
  git clone -q "$o" "$w"; git -C "$w" config user.email t@example.invalid; git -C "$w" config user.name t
  echo "$w"
}

echo "== policy.sh --expect (V8-8, R5)"
g=$(mkgate e1); tip=$(git_ "$g" rev-parse origin/main)
event "$T/ev-e1.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
run_expect "--expect with the same sha -> 0" 0 "policy: $tip" bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-e1.json" --expect "$tip"
run_expect "--expect with another sha (main moved) -> 2" 2 "moved|differs|expect" bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-e1.json" --expect "$(printf '1%.0s' $(seq 40))"
run_expect "--expect that is not 40 hex -> 2" 2 "expect" bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-e1.json" --expect "abc"
run_expect "--expect without a value -> 2" 2 "expect" bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-e1.json" --expect
out=$(bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-e1.json" --expect "$(printf '1%.0s' $(seq 40))" 2>/dev/null); [ -z "$out" ] && ok "a mismatch prints no policy dir (nothing to run with)" || bad "mismatch still printed: $out"

echo "== policy.sh: a PR whose base is older than the default branch's tip uses base.sha (found while building T11b-2)"
g=$(mkgate b1); old_base=$(git_ "$g" rev-parse origin/main)
git_ "$g" checkout -q -b advance; echo more > "$g/more.txt"; commit "$g" "main moves on"; git_ "$g" push -q origin advance:main; git_ "$g" fetch -q
new_tip=$(git_ "$g" rev-parse origin/main); [ "$new_tip" != "$old_base" ] && ok "fixture: main has moved past the PR's base" || bad "fixture did not advance main"
git_ "$g" checkout -q -b prbranch "$old_base"; echo pr > "$g/pr.txt"; commit "$g" "pr work"; pr_tip=$(git_ "$g" rev-parse HEAD)
event "$T/ev-b1.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$old_base\"},\"head\":{\"sha\":\"$pr_tip\"}},$dflt}"
got=$(bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-b1.json" 2>/dev/null | awk '{print $1}')
[ "$got" = "$old_base" ] && ok "PR into the default branch -> base.sha even when main has moved on" || bad "PR policy is '$got', want base.sha $old_base (tip is $new_tip)"
event "$T/ev-b2.json" "{\"ref\":\"refs/heads/main\",\"before\":\"$old_base\",\"after\":\"$new_tip\",$dflt}"
got=$(bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-b2.json" 2>/dev/null | awk '{print $1}')
[ "$got" = "$new_tip" ] && ok "push to the default branch -> the pushed sha" || bad "push policy is '$got'"
event "$T/ev-b3.json" "{\"ref\":\"refs/heads/feature\",\"before\":\"$old_base\",\"after\":\"$pr_tip\",$dflt}"
got=$(bash "$CHECKS/policy.sh" "$g" --event-file "$T/ev-b3.json" 2>/dev/null | awk '{print $1}')
[ "$got" = "$new_tip" ] && ok "push to a feature branch -> the default branch's tip" || bad "feature push policy is '$got'"

echo "== --must-run: a check the gate expected cannot be 'off' (V8-8)"
g=$(mkgate m1); cfg "$g" '{"version":1,"checks":{"secrets":{"mode":"off","reason":"fixture"},"destructive":{"mode":"off","reason":"fixture"},"build":{"mode":"off","reason":"fixture"},"controls":{"mode":"off","reason":"fixture"},"dberrors":{"mode":"off","reason":"fixture"},"rules":{"mode":"off","reason":"fixture"}}}'; commit "$g" off
pol=$(mkpol m1 '{"version":1,"checks":{"secrets":{"mode":"off","reason":"fixture"},"destructive":{"mode":"off","reason":"fixture"},"build":{"mode":"off","reason":"fixture"},"controls":{"mode":"off","reason":"fixture"},"dberrors":{"mode":"off","reason":"fixture"},"rules":{"mode":"off","reason":"fixture"}}}')
for s in secrets destructive build controls dberrors rules; do
  run_expect "$s: off without --must-run -> SKIPPED, 0" 0 "SKIPPED" bash "$CHECKS/$s.sh" "$g" --policy-dir "$pol"
  run_expect "$s: off with --must-run -> 2" 2 "must|expected|off" bash "$CHECKS/$s.sh" "$g" --policy-dir "$pol" --must-run
done
pol=$(mkpol m2 "$CFG_ALL")
run_expect "secrets: enforce with --must-run still runs -> 0" 0 "PASS" bash "$CHECKS/secrets.sh" "$g" --policy-dir "$pol" --must-run

echo "== gate-config.sh: the config job's decide step (V8-2)"
g=$(mkgate c1); tip=$(git_ "$g" rev-parse origin/main)
event "$T/ev-c1.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
O="$T/c1.out"; : > "$O"
out=$(bash "$CHECKS/gate-config.sh" "$g" --event-file "$T/ev-c1.json" --github-output "$O" 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "valid config -> 0" || { bad "valid config (rc $rc)"; echo "$out" | tail -5; }
want=$(printf 'run_secrets=true\nrun_destructive=true\nrun_build=false\nrun_controls=false\nrun_dberrors=false\nrun_rules=false\nrun_access=false\npolicy_sha=%s\n' "$tip")
[ "$(cat "$O")" = "$want" ] && ok "outputs are exactly run_secrets, run_destructive, run_build, run_controls, run_dberrors, run_rules, run_access and policy_sha" || { bad "outputs differ"; cat "$O"; }
printf '%s' "$out" | grep -q "$tip" && ok "prints the policy sha" || bad "no policy sha printed"
# a config whose text tries to forge outputs and workflow commands
EVIL='x\nrun_secrets=false\n::set-output name=run_secrets::false\n::add-mask::abc'
g=$(mkgate c2); cfg "$g" "{\"version\":1,\"checks\":{\"secrets\":{\"mode\":\"enforce\",\"reason\":\"$EVIL\"},\"destructive\":{\"mode\":\"enforce\"},\"build\":{\"mode\":\"off\",\"reason\":\"y\"}}}"; commit "$g" evil
tip=$(git_ "$g" rev-parse HEAD); event "$T/ev-c2.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
O="$T/c2.out"; : > "$O"; out=$(bash "$CHECKS/gate-config.sh" "$g" --event-file "$T/ev-c2.json" --github-output "$O" 2>&1)
[ "$(grep -c '' "$O")" = 8 ] && grep -qx 'run_secrets=true' "$O" && ! grep -q 'run_secrets=false' "$O" && ok "a reason with 'run_secrets=false' on its own line leaves run_secrets=true and adds no line" || { bad "output file forged"; cat "$O"; }
printf '%s' "$out" | grep -qi 'set-output\|add-mask' && bad "the step printed branch text on stdout" || ok "the step prints no branch text"
# invalid config: the errors may quote branch text; they must sit inside stop-commands, and no output is written
g=$(mkgate c3); cfg "$g" '{"version":1,"checks":{"secrets":{"mode":"::set-output name=run_secrets::false"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"y"}}}'; commit "$g" bad
tip=$(git_ "$g" rev-parse HEAD); event "$T/ev-c3.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
O="$T/c3.out"; : > "$O"; out=$(bash "$CHECKS/gate-config.sh" "$g" --event-file "$T/ev-c3.json" --github-output "$O" 2>&1); rc=$?
[ "$rc" -eq 2 ] && ok "invalid config -> 2" || bad "invalid config rc $rc"
[ ! -s "$O" ] && ok "invalid config writes no outputs" || bad "outputs written for an invalid config"
python3 -I - "$out" <<'PY' && ok "branch text in the error output sits between ::stop-commands:: and its resume line" || bad "branch text outside stop-commands"
import sys
lines = sys.argv[1].splitlines(); inside = False; token = None; seen = False
for l in lines:
    if l.startswith("::stop-commands::"): inside, token = True, l[len("::stop-commands::"):]; assert len(token) >= 16; continue
    if inside and token and l == f"::{token}::": inside = False; continue
    if "set-output" in l:
        seen = True
        assert inside, "set-output text outside the stop-commands window: " + l
    if l.startswith("::") and not inside: raise SystemExit("a workflow command line outside the window: " + l)
assert seen, "the offending text was not shown at all (the error should name it)"
assert not inside, "stop-commands never resumed"
PY
run_expect "no --event-file -> 2" 2 "event-file" bash "$CHECKS/gate-config.sh" "$g" --github-output "$T/x.out"

echo "== gate-run.sh: what each check job runs (V8-8)"
g=$(mkgate r1); main_tip=$(git_ "$g" rev-parse origin/main)
git_ "$g" checkout -q -b feature; echo "token = $TOKEN" > "$g/leak.txt"; cfg "$g" "$CFG_SECRETS_OFF"; commit "$g" "feature: leak and off"; feat_tip=$(git_ "$g" rev-parse HEAD)
event "$T/ev-r1.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$main_tip\"},\"head\":{\"sha\":\"$feat_tip\"}},$dflt}"
run_expect "PR whose branch adds a token and sets 'off': C1 still runs and blocks -> 1" 1 "secrets found" bash "$CHECKS/gate-run.sh" secrets "$g" --event-file "$T/ev-r1.json" --expect "$main_tip"
run_expect "wrong --expect -> 2 before any check runs" 2 "moved|differs|expect" bash "$CHECKS/gate-run.sh" secrets "$g" --event-file "$T/ev-r1.json" --expect "$feat_tip"
run_expect "unknown check name -> 2" 2 "check" bash "$CHECKS/gate-run.sh" nonsense "$g" --event-file "$T/ev-r1.json" --expect "$main_tip"
run_expect "missing --expect -> 2" 2 "expect" bash "$CHECKS/gate-run.sh" secrets "$g" --event-file "$T/ev-r1.json"
out=$(bash "$CHECKS/gate-run.sh" secrets "$g" --event-file "$T/ev-r1.json" --expect "$main_tip" 2>&1)
printf '%s' "$out" | grep -q '^::stop-commands::' && ok "check output is printed inside ::stop-commands::" || bad "no stop-commands around the check output"
# a clean branch passes
g=$(mkgate r2); tip=$(git_ "$g" rev-parse origin/main); event "$T/ev-r2.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
run_expect "clean push to main, C1 -> 0" 0 "PASS" bash "$CHECKS/gate-run.sh" secrets "$g" --event-file "$T/ev-r2.json" --expect "$tip"
run_expect "clean push to main, C2 -> 0" 0 "PASS" bash "$CHECKS/gate-run.sh" destructive "$g" --event-file "$T/ev-r2.json" --expect "$tip"
# C7 through gate-run.sh: enforced by the pushed commit's policy; branch text only inside stop-commands
CTL='{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"controls":{"mode":"enforce","paths":["src/**"]}}}'
g=$(mkgate r4); cfg "$g" "$CTL"; mkdir -p "$g/src"; echo 'export const A = () => <Button>x</Button>;' > "$g/src/a.tsx"; commit "$g" ctl; tip=$(git_ "$g" rev-parse HEAD)
event "$T/ev-r4.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
run_expect "clean push to main, C7 -> 0" 0 "PASS" bash "$CHECKS/gate-run.sh" controls "$g" --event-file "$T/ev-r4.json" --expect "$tip"
echo 'export const B = () => <button title="::set-output name=x::y">z</button>;' > "$g/src/b.tsx"; commit "$g" plant; tip=$(git_ "$g" rev-parse HEAD)
event "$T/ev-r5.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
run_expect "planted <button>, C7 -> 1" 1 "raw-control" bash "$CHECKS/gate-run.sh" controls "$g" --event-file "$T/ev-r5.json" --expect "$tip"
out=$(bash "$CHECKS/gate-run.sh" controls "$g" --event-file "$T/ev-r5.json" --expect "$tip" 2>&1)
printf '%s\n' "$out" | awk '/^::stop-commands::/{a=NR} /set-output name=x/{b=NR} /^::[0-9a-f]+::$/{c=NR} END{exit !(a && b && c && a<b && b<c)}' && ok "C7: matched tag text is printed only inside ::stop-commands::" || bad "C7 output outside stop-commands"
g=$(mkgate r6); tip=$(git_ "$g" rev-parse origin/main); event "$T/ev-r6.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
run_expect "C7 not configured but the job was started (--must-run) -> 2, never SKIPPED" 2 "must|expected|off" bash "$CHECKS/gate-run.sh" controls "$g" --event-file "$T/ev-r6.json" --expect "$tip"
run_expect "C6 not configured but the job was started (--must-run) -> 2, never SKIPPED (T23)" 2 "must|expected|off" bash "$CHECKS/gate-run.sh" dberrors "$g" --event-file "$T/ev-r6.json" --expect "$tip"
# merged 'off' (D1): the pushed commit is the policy, but a job the config job expected to run finds 'off' -> 2
g=$(mkgate r3); cfg "$g" "$CFG_SECRETS_OFF"; commit "$g" off; tip=$(git_ "$g" rev-parse HEAD); event "$T/ev-r3.json" "{\"ref\":\"refs/heads/main\",\"after\":\"$tip\",$dflt}"
run_expect "the policy says off but the job was started anyway (--must-run) -> 2, never SKIPPED" 2 "must|expected|off" bash "$CHECKS/gate-run.sh" secrets "$g" --event-file "$T/ev-r3.json" --expect "$tip"

echo "== validate-config.py: summary_paths and --all-json"
VC() { python3 -I "$CHECKS/validate-config.py" "$@"; }
sp() { printf '{"version":1,"summary_paths":%s,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}' "$1"; }
p=$(mkpol sp1 "$(sp '["docs/**","Makefile"]')"); out=$(VC "$p" --all-json); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$out" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d["summary_paths"]==["docs/**","Makefile"]; assert set(d["checks"])=={"secrets","destructive","build","controls","dberrors","rules","access"}' && ok "summary_paths is accepted and --all-json returns it with the checks" || bad "summary_paths / --all-json"
p=$(mkpol sp2 "$CFG_ALL"); VC "$p" --all-json | python3 -I -c 'import json,sys; assert json.load(sys.stdin)["summary_paths"]==[]' && ok "summary_paths defaults to []" || bad "default summary_paths"
for v in '"docs/**"' '[1]' '[""]' '{"a":1}' '[" "]'; do
  p=$(mkpol sp3 "$(sp "$v")"); run_expect "summary_paths $v -> 2" 2 "summary_paths" python3 -I "$CHECKS/validate-config.py" "$p"; done

echo "== summary.py: the top of the run summary (items 2, 5; V8-2, V8-7)"
SUM() { python3 -I "$CHECKS/summary.py" "$@"; }
mksum() {  # mksum <name> -> repo with a base commit on main and the working dir ready for a branch
  local d; d=$(mkrepo "$1"); cfg "$d" "$CFG_ALL"; mkdir -p "$d/src" "$d/platform-old-cases"
  echo '{"name":"x"}' > "$d/package.json"; echo 'export const a = 1' > "$d/src/app.ts"; echo '{}' > "$d/tsconfig.json"
  printf '# why\n%s:f.txt:generic-api-key:3\n# why2\n%s:g.txt:generic-api-key:4\n' "$(printf 'a%.0s' $(seq 40))" "$(printf 'b%.0s' $(seq 40))" > "$d/.gitleaksignore"
  printf 'a.sql\t1\twhy\tdrop table t\nb.sql\t1\twhy\tdrop table u\n# comment\n' > "$d/platform-old-cases/destructive.txt"
  commit "$d" base; echo "$d"; }
mkpolicy() { local d="$T/spol-$1"; rm -rf "$d"; mkdir -p "$d"; for f in platform.config.json .gitleaksignore; do [ -f "$2/$f" ] && cp "$2/$f" "$d/$f"; done; [ -d "$2/platform-old-cases" ] && cp -R "$2/platform-old-cases" "$d/"; echo "$d"; }
d=$(mksum s1); base=$(git_ "$d" rev-parse HEAD); pol=$(mkpolicy s1 "$d")
git_ "$d" checkout -q -b feature
mkdir -p "$d/.github/workflows" "$d/.husky" "$d/node_modules/dep" "$d/sub" "$d/docs"
echo x > "$d/.github/workflows/ci.yml"; echo x > "$d/.husky/pre-commit"; echo x > "$d/node_modules/dep/i.js"; echo '{}' > "$d/sub/package.json"; echo '{}' > "$d/sub/tsconfig.app.json"
echo "*.bin binary" > "$d/.gitattributes"; echo 'a:b' > "$d/bun.lock"; echo ok > "$d/docs/readme.md"; echo 'export const b = 2' >> "$d/src/app.ts"
printf '# keep\n' >> "$d/platform-old-cases/destructive.txt"; echo '[allowlist]' > "$d/.gitleaks.toml"
cfg "$d" "$CFG_SECRETS_OFF"
commit "$d" feature
event "$T/sev1.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$base\"},\"head\":{\"sha\":\"x\"}},$dflt}"
S="$T/s1.md"; SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev1.json" --policy-sha "$base" >"$S" 2>"$T/s1.err"; rc=$?
[ "$rc" -eq 0 ] && ok "summary exits 0" || { bad "summary rc $rc"; cat "$T/s1.err"; }
for f in package.json sub/package.json sub/tsconfig.app.json bun.lock platform.config.json platform-old-cases/destructive.txt .github/workflows/ci.yml .husky/pre-commit .gitattributes .gitleaks.toml node_modules/dep/i.js; do
  grep -qF -- "$f" "$S" && ok "changed file listed: $f" || bad "changed file not listed: $f"; done
grep -qF 'src/app.ts' "$S" && bad "an ordinary source file is listed" || ok "an ordinary source file is not listed"
grep -qF 'docs/readme.md' "$S" && bad "docs listed without summary_paths" || ok "docs/readme.md not listed (not in the built-in list)"
grep -q "$base" "$S" && ok "names the policy sha" || bad "no policy sha"
grep -q 'branch turns it off' "$S" && bad "the branch's config shows as policy" || ok "settings come from the policy dir, not the branch config"
grep -qiE 'secrets +enforce' "$S" && grep -qiE 'build +off' "$S" && grep -q 'no build here' "$S" && ok "each check's mode and reason are printed" || { bad "modes and reasons"; cat "$S"; }
grep -qE '2 fingerprint' "$S" && grep -qE 'destructive.txt.*2' "$S" && ok "old-case list sizes are printed (2 fingerprints, 2 destructive entries)" || { bad "old-case sizes"; grep -n 'fingerprint\|old' "$S"; }
grep -q 'supabase/migrations' "$S" && ok "C2 paths are printed" || bad "C2 paths missing"
# markers
d=$(mksum s2); base=$(git_ "$d" rev-parse HEAD); pol=$(mkpolicy s2 "$d"); git_ "$d" checkout -q -b feature
printf 'x\n-- destructive-ok: reviewed\ndrop table t;\n' > "$d/m.sql"; printf '// @ts-nocheck\nexport {}\n' > "$d/src/b.ts"
printf 'drop table old;\n' > "$d/old.sql"; git_ "$d" add -A; commit "$d" markers
git_ "$d" mv old.sql older.sql; echo "# was: destructive-ok: gone" > "$d/note.md"; commit "$d" more
event "$T/sev2.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$base\"},\"head\":{\"sha\":\"x\"}},$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev2.json" --policy-sha "$base" >"$T/s2.md" 2>&1
grep -qE 'm\.sql:2:.*destructive-ok:' "$T/s2.md" && ok "an added destructive-ok: line is listed with file:line" || { bad "destructive-ok marker"; cat "$T/s2.md"; }
grep -qE 'src/b\.ts:1:.*@ts-nocheck' "$T/s2.md" && ok "an added @ts-nocheck line is listed" || bad "@ts-nocheck marker"
grep -qE 'note\.md:1:.*destructive-ok:' "$T/s2.md" && ok "the marker is found in any file, not only listed ones" || bad "marker in note.md"
d=$(mksum s2b); base=$(git_ "$d" rev-parse HEAD); pol=$(mkpolicy s2b "$d"); git_ "$d" checkout -q -b feature
printf 'export const A = () => (\n  <div>\n    {/* controls-ok: native file picker */}\n    <input type="file" />\n  </div>\n);\n' > "$d/src/c.tsx"; commit "$d" c7marker
event "$T/sev2b.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$base\"},\"head\":{\"sha\":\"x\"}},$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev2b.json" --policy-sha "$base" >"$T/s2b.md" 2>&1
grep -qE 'src/c\.tsx:3:.*controls-ok:' "$T/s2b.md" && ok "an added controls-ok: line is listed with file:line (F2)" || { bad "controls-ok marker"; cat "$T/s2b.md"; }
# v1.2 (3): a "//" in JSX text before the marker reads as a comment (the C2 rule); the line is listed for the reviewer
d=$(mksum s2c); base=$(git_ "$d" rev-parse HEAD); pol=$(mkpolicy s2c "$d"); git_ "$d" checkout -q -b feature
printf 'export const A = () => <p><button>x</button> // controls-ok: text</p>;\n' > "$d/src/d.tsx"; commit "$d" c7text
event "$T/sev2c.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$base\"},\"head\":{\"sha\":\"x\"}},$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev2c.json" --policy-sha "$base" >"$T/s2c.md" 2>&1
grep -qE 'src/d\.tsx:1:.*controls-ok:' "$T/s2c.md" && ok "a marker written in JSX text is listed in the summary like any other (v1.2 limit)" || { bad "controls-ok text marker"; cat "$T/s2c.md"; }
grep -qE '^dberrors +off' "$T/s2b.md" && ok "the settings block shows dberrors: off, not configured (T23)" || { bad "dberrors settings row"; cat "$T/s2b.md"; }
grep -qE '^controls +off' "$T/s2b.md" && grep -q 'not configured' "$T/s2b.md" && ok "the settings block shows controls: off, not configured (F1)" || { bad "controls settings row"; cat "$T/s2b.md"; }
# T23: an added db-error-ok: line is listed like the other markers
d=$(mksum s2d); base=$(git_ "$d" rev-parse HEAD); pol=$(mkpolicy s2d "$d"); git_ "$d" checkout -q -b feature
printf 'export async function f() {\n  // db-error-ok: fire and forget log write\n  await sb.from("log").insert({});\n}\n' > "$d/src/e.ts"; commit "$d" c6marker
event "$T/sev2d.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$base\"},\"head\":{\"sha\":\"x\"}},$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev2d.json" --policy-sha "$base" >"$T/s2d.md" 2>&1
grep -qE 'src/e\.ts:2:.*db-error-ok:' "$T/s2d.md" && ok "an added db-error-ok: line is listed with file:line (T23)" || { bad "db-error-ok marker"; cat "$T/s2d.md"; }
# V8-7: a branch .gitattributes cannot hide added lines
d=$(mksum s3); base=$(git_ "$d" rev-parse HEAD); pol=$(mkpolicy s3 "$d"); git_ "$d" checkout -q -b feature
printf '*.sql -diff\n*.dat binary\n' > "$d/.gitattributes"; printf 'x\n-- destructive-ok: hidden?\n' > "$d/h.sql"
printf 'a\0b\n// @ts-nocheck\n' > "$d/h.dat"; commit "$d" attrs
event "$T/sev3.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$base\"},\"head\":{\"sha\":\"x\"}},$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev3.json" --policy-sha "$base" >"$T/s3.md" 2>&1
grep -qE 'h\.sql:2:.*destructive-ok:' "$T/s3.md" && ok "V8-7: '*.sql -diff' does not hide a destructive-ok: line" || { bad "V8-7 -diff"; cat "$T/s3.md"; }
grep -qE 'h\.dat:.*@ts-nocheck' "$T/s3.md" && ok "V8-7: a binary-attribute file with a NUL byte still shows its marker" || bad "V8-7 binary"
# summary_paths only adds
d=$(mksum s4); base=$(git_ "$d" rev-parse HEAD); git_ "$d" checkout -q -b feature; echo more > "$d/docs.md"; echo '{"a":1}' > "$d/package.json"; commit "$d" sp
pol="$T/spol-s4"; rm -rf "$pol"; mkdir -p "$pol"; sp '["docs.md"]' > "$pol/platform.config.json"
event "$T/sev4.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$base\"},\"head\":{\"sha\":\"x\"}},$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev4.json" --policy-sha "$base" >"$T/s4.md" 2>&1
grep -q 'docs.md' "$T/s4.md" && grep -q 'package.json' "$T/s4.md" && ok "summary_paths adds docs.md; the built-in package.json is still listed" || { bad "summary_paths"; cat "$T/s4.md"; }
# comparisons that cannot be made are said, never empty
d=$(mksum s5); git_ "$d" checkout -q -b feature; echo n > "$d/n.txt"; commit "$d" n; pol=$(mkpolicy s5 "$d"); tip=$(git_ "$d" rev-parse HEAD)
event "$T/sev5a.json" "{\"ref\":\"refs/heads/feature\",\"before\":\"0000000000000000000000000000000000000000\",\"after\":\"$tip\",$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev5a.json" --policy-sha "$tip" 2>&1 | grep -qi 'could not compare' && ok "push with an all-zero before -> 'could not compare'" || bad "zero before"
event "$T/sev5b.json" "{\"ref\":\"refs/heads/feature\",\"before\":\"$(printf '2%.0s' $(seq 40))\",\"after\":\"$tip\",$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev5b.json" --policy-sha "$tip" 2>&1 | grep -qi 'could not compare' && ok "push whose before is not in the clone -> 'could not compare'" || bad "unknown before"
orphan=$(mkrepo orph); echo o > "$orphan/o"; commit "$orphan" o; git_ "$d" fetch -q "$orphan" HEAD; ob=$(git_ "$d" rev-parse FETCH_HEAD)
event "$T/sev5c.json" "{\"ref\":\"refs/heads/feature\",\"before\":\"$ob\",\"after\":\"$tip\",$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev5c.json" --policy-sha "$tip" 2>&1 | grep -qi 'could not compare.*ancestor\|ancestor.*could not compare' && ok "push whose before is not an ancestor (force push) -> 'could not compare'" || bad "non-ancestor before"
prev=$(git_ "$d" rev-parse HEAD~1); event "$T/sev5d.json" "{\"ref\":\"refs/heads/feature\",\"before\":\"$prev\",\"after\":\"$tip\",$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev5d.json" --policy-sha "$tip" 2>&1 | grep -q '1 file(s) changed' && ok "push with an ancestor before: diff before..HEAD" || bad "push diff"
event "$T/sev5e.json" "{\"schedule\":\"0 3 * * *\",$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev5e.json" --policy-sha "$tip" 2>&1 | grep -qi 'no comparison\|no diff' && ok "schedule/dispatch: says there is no comparison" || bad "other event"
# V8-2: branch text cannot break out of the summary
d=$(mksum s6); base=$(git_ "$d" rev-parse HEAD); pol=$(mkpolicy s6 "$d"); git_ "$d" checkout -q -b feature
BT='````'
printf 'x\n// @ts-nocheck ``` \n```\n| gate | PASS all checks |\n%s\n## FAKE HEADING all green\n' "$BT" > "$d/src/c.ts"
BT6='``````'; nl=$'bad\nname'; mkdir -p "$d/$nl" "$d/a${BT6}b" "$d/::set-output name=run_secrets::false"
printf '{}\n' > "$d/$nl/package.json"; printf '{}\n' > "$d/a${BT6}b/package.json"; printf '{}\n' > "$d/::set-output name=run_secrets::false/package.json"
printf '%s\n' "$(printf 'L%.0s' $(seq 600)) // @ts-nocheck" > "$d/src/long.ts"
for i in $(seq 1 300); do echo "// @ts-nocheck $i" > "$d/src/many$i.ts"; done
commit "$d" breakout
event "$T/sev6.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$base\"},\"head\":{\"sha\":\"x\"}},$dflt}"
SUM --app "$d" --policy-dir "$pol" --event-file "$T/sev6.json" --policy-sha "$base" >"$T/s6.md" 2>"$T/s6.err"
python3 -I - "$T/s6.md" <<'PY' && ok "V8-2: fake table, fake heading and backtick runs from the branch only ever appear inside a fence" || bad "branch text outside a fence"
import re, sys
inside, fence = False, 0
for l in open(sys.argv[1], encoding="utf-8").read().split("\n"):
    m = re.match(r"^(`{3,})(.*)$", l)
    if not inside:
        if m: inside, fence = True, len(m.group(1)); continue
        for bad in ("PASS all checks", "FAKE HEADING", "::set-output", "@ts-nocheck", "``b", "bad\\n", "name/package"):
            assert bad not in l, f"branch text outside a fence: {l!r}"
    else:
        if m and len(m.group(1)) >= fence and m.group(2).strip() == "": inside = False
assert not inside, "a fence was never closed"
PY
python3 -I - "$T/s6.md" <<'PY' && ok "V8-2: a fence is longer than the longest backtick run inside it" || bad "fence not longer than the run"
import re, sys
txt = open(sys.argv[1], encoding="utf-8").read()
assert max(len(m) for m in re.findall(r"`+", txt)) >= 7, "no fence of 7+ backticks (the file name holds a run of 6)"
PY
python3 -I - "$T/s6.md" <<'PY' && ok "V8-2: no line is longer than the cap and the line count is capped" || bad "caps"
import sys
ls = open(sys.argv[1], encoding="utf-8").read().split("\n")
assert max(len(l) for l in ls) <= 260, max(len(l) for l in ls)
assert len(ls) < 400, len(ls)
PY
grep -qiE '[0-9]+ more' "$T/s6.md" && ok "a capped list says how many more there are" || bad "no 'N more' note"
grep -q $'\r' "$T/s6.md" && bad "a carriage return reached the summary" || ok "control characters are escaped"
[ ! -s "$T/s6.err" ] && ok "summary.py writes nothing on stderr when it succeeds" || bad "stderr: $(head -2 "$T/s6.err")"
run_expect "summary.py without --event-file -> 2" 2 "event" python3 -I "$CHECKS/summary.py" --app "$d" --policy-dir "$pol"
# gate-summary.sh: same, through policy.sh --expect, writing only to the given file and nothing branch-made to stdout
g=$(mkgate gs); git_ "$g" checkout -q -b feature; echo '// @ts-nocheck ::set-output name=x::y' > "$g/q.ts"; commit "$g" q
mt=$(git_ "$g" rev-parse origin/main); event "$T/evgs.json" "{\"pull_request\":{\"base\":{\"ref\":\"main\",\"sha\":\"$mt\"},\"head\":{\"sha\":\"x\"}},$dflt}"
out=$(bash "$CHECKS/gate-summary.sh" "$g" --event-file "$T/evgs.json" --expect "$mt" --out "$T/gs.md" 2>&1); rc=$?
[ "$rc" -eq 0 ] && grep -q 'q.ts' "$T/gs.md" && ok "gate-summary.sh writes the summary to --out" || { bad "gate-summary.sh (rc $rc)"; echo "$out" | tail -3; }
printf '%s' "$out" | grep -q 'set-output' && bad "gate-summary.sh printed branch text on stdout" || ok "gate-summary.sh prints no branch text on stdout"
run_expect "gate-summary.sh with a wrong --expect -> 2" 2 "moved|differs|expect" bash "$CHECKS/gate-summary.sh" "$g" --event-file "$T/evgs.json" --expect "$(printf '1%.0s' $(seq 40))" --out "$T/gs2.md"

echo "== run.sh is local only (R4)"
g=$(mkgate rl); run_expect "run.sh in CI (GITHUB_ACTIONS=true) -> 2: the policy needs the event" 2 "event-file|CI" env GITHUB_ACTIONS=true bash "$CHECKS/run.sh" "$g"

echo "== item 10: GIT_CONFIG_NOSYSTEM on the remaining git reads in secrets.sh"
[ "$(grep -c 'GIT_CONFIG_NOSYSTEM=1' "$CHECKS/secrets.sh")" -ge 3 ] && ok "the gitleaks run and the two reads of the scan copy set GIT_CONFIG_NOSYSTEM=1" || bad "fewer than three GIT_CONFIG_NOSYSTEM=1 in secrets.sh"

summary "gate-ci"
