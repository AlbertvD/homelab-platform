#!/usr/bin/env bash
# Self-tests for checks/ (C1 secrets, C2 destructive, C5 build, validator, fetch-tool).
# Real scripts on fixture repos built in a temp dir. Needs network (pinned tool downloads).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"

# R11: strip git variables and anything secret-looking from the test environment
for v in $(env | cut -d= -f1 | grep -E '^GIT_|TOKEN|SECRET|PASSWORD|API_KEY|CREDENTIAL' || true); do unset "$v"; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export CHECKS_TOOLS_DIR="$T/tools"   # one download per test run
PASS=0; FAILN=0

ok()   { PASS=$((PASS+1)); echo "  ok   $1"; }
bad()  { FAILN=$((FAILN+1)); echo "  FAIL $1"; }
# expect <name> <rc> <script> <repo> [grep-pattern-in-output]
expect() {
  local name="$1" want="$2" script="$3" repo="$4" pat="${5:-}" out rc
  out=$(bash "$CHECKS/$script" "$repo" 2>&1); rc=$?
  if [ "$rc" -ne "$want" ]; then bad "$name (want exit $want, got $rc)"; printf '%s\n' "$out" | tail -8 | sed 's/^/       /'
  elif [ -n "$pat" ] && ! printf '%s' "$out" | grep -qiE -- "$pat"; then bad "$name (exit ok, output lacks /$pat/)"; printf '%s\n' "$out" | tail -5 | sed 's/^/       /'
  else ok "$name"; fi
}
git_() { git -C "$1" "${@:2}"; }
mkrepo() {  # mkrepo <name> -> $T/<name>, one commit
  local d="$T/$1"; rm -rf "$d"; mkdir -p "$d"
  git -C "$d" init -q -b main; git -C "$d" config user.email t@example.invalid; git -C "$d" config user.name t
  echo "$d"
}
commit() { git -C "$1" add -A && git -C "$1" commit -q -m "${2:-c}"; }
cfg() {  # cfg <repo> <json>
  printf '%s\n' "$2" > "$1/platform.config.json"
}
CFG_ALL='{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"no build here"}}}'

echo "== validator"
V() { python3 -I "$CHECKS/validate-config.py" "$@"; }
d=$(mkrepo v); cfg "$d" "$CFG_ALL"
V "$d" >/dev/null 2>&1 && ok "valid → 0" || bad "valid → 0"
V "$d" | grep -q 'run.build=false' && V "$d" | grep -q 'run.secrets=true' && ok "run= lines" || bad "run= lines"
chk() { cfg "$d" "$2"; V "$d" >/dev/null 2>&1; [ $? -eq 2 ] && ok "$1 → 2" || bad "$1 → 2"; }
rm "$d/platform.config.json"; V "$d" >/dev/null 2>&1; [ $? -eq 2 ] && ok "missing → 2" || bad "missing → 2"
chk "bad JSON" '{not json'
chk "unknown check" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"nope":{"mode":"enforce"}}}'
chk "off without reason" '{"version":1,"checks":{"secrets":{"mode":"off"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}'
chk "baseline mode" '{"version":1,"checks":{"secrets":{"mode":"baseline"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}'
chk "unknown key" '{"version":1,"checks":{"secrets":{"mode":"enforce","comment":"hi"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}'
chk "exclude without reason" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce","exclude":[{"glob":"a/**"}]},"build":{"mode":"off","reason":"x"}}}'
chk "missing check" '{"version":1,"checks":{"secrets":{"mode":"enforce"}}}'
chk "enforce build, no commands" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"enforce"}}}'

echo "== fetch-tool"
printf 'gitleaks\t8.30.1\t%s\thttps://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz\t%064d\tgitleaks\n' linux-x64 0 > "$T/badtools.tsv"
printf 'gitleaks\t8.30.1\t%s\thttps://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_darwin_arm64.tar.gz\t%064d\tgitleaks\n' darwin-arm64 0 >> "$T/badtools.tsv"
out=$(CHECKS_TOOLS_FILE="$T/badtools.tsv" bash "$CHECKS/fetch-tool.sh" gitleaks "$T/bad-dest" 2>&1); rc=$?
[ $rc -eq 2 ] && printf '%s' "$out" | grep -q 'checksum mismatch' && ok "bad checksum → 2" || { bad "bad checksum → 2 (rc=$rc)"; echo "$out"; }
[ ! -e "$T/bad-dest/gitleaks-8.30.1/gitleaks" ] && ok "bad download leaves no binary" || bad "bad download leaves no binary"
bash "$CHECKS/fetch-tool.sh" nosuchtool "$T/x" >/dev/null 2>&1; [ $? -eq 2 ] && ok "unknown tool → 2" || bad "unknown tool → 2"
GL=$(bash "$CHECKS/fetch-tool.sh" gitleaks "$T/tools") && [ -x "$GL" ] && ok "gitleaks fetched and verified" || bad "gitleaks fetch"

echo "== C1 secrets"
TOKEN="ghp_$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 36)"
d=$(mkrepo s1); cfg "$d" "$CFG_ALL"; echo "hello" > "$d/a.txt"; commit "$d"
expect "clean → 0" 0 secrets.sh "$d" "gitleaks scanned 1 commits of 1"
echo "token = $TOKEN" > "$d/leak.txt"; commit "$d" leak; git_ "$d" rm -q leak.txt; commit "$d" remove
expect "planted token in history (removed later) → 1" 1 secrets.sh "$d" "secrets found"
fp=$(cd "$d" && "$GL" git . --config "$CHECKS/gitleaks-default.toml" --log-opts HEAD --exit-code 0 --no-banner --report-format json --report-path "$T/r.json" >/dev/null 2>&1; python3 -I -c 'import json;print(json.load(open("'"$T"'/r.json"))[0]["Fingerprint"])')
printf '%s\n' "$fp" > "$d/.gitleaksignore"; commit "$d" ign
expect "fingerprint in root .gitleaksignore without reason → 1" 1 secrets.sh "$d" "without a reason"
printf '# test fixture token, generated at runtime\n%s\n' "$fp" > "$d/.gitleaksignore"; commit "$d" ign2
expect "fingerprint with reason → 0" 0 secrets.sh "$d" "1 old cases listed"
d=$(mkrepo s2); cfg "$d" "$CFG_ALL"; echo "token = $TOKEN # gitleaks:allow" > "$d/leak.txt"; commit "$d"
expect "gitleaks:allow on the line → 1" 1 secrets.sh "$d" "secrets found"
d=$(mkrepo s3); cfg "$d" "$CFG_ALL"; echo "token = $TOKEN" > "$d/leak.txt"
printf '[allowlist]\npaths = [".*"]\n' > "$d/.gitleaks.toml"; commit "$d"
expect "caller .gitleaks.toml allowing all → still 1 (and reported)" 1 secrets.sh "$d" "gitleaks.toml is ignored"
d=$(mkrepo s4); cfg "$d" "$CFG_ALL"; echo hi > "$d/a"; commit "$d"; echo hi2 > "$d/a"; commit "$d"
git clone -q --depth 1 "file://$d" "$T/s4-shallow"
expect "shallow clone → 2" 2 secrets.sh "$T/s4-shallow" "shallow"
d=$(mkrepo s5); cfg "$d" "$CFG_ALL"; git_ "$d" add -A; expect "no commits → 2" 2 secrets.sh "$d"
d=$(mkrepo s6); cfg "$d" '{"version":1,"checks":{"secrets":{"mode":"off","reason":"not here"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}'; echo hi >"$d/a"; commit "$d"
expect "off with reason → skipped, 0" 0 secrets.sh "$d" "SKIPPED"
bash "$CHECKS/secrets.sh" "$T/nonexistent" >/dev/null 2>&1; [ $? -eq 2 ] && ok "bad repo path → 2" || bad "bad repo path → 2"
d=$(mkrepo s7); rm -f "$d/platform.config.json"; echo hi >"$d/a"; commit "$d"
expect "no config → 2" 2 secrets.sh "$d" "platform.config.json"

echo "== C2 destructive"
newd() { d=$(mkrepo "$1"); cfg "$d" "$CFG_ALL"; mkdir -p "$d/supabase/migrations"; }
newd c0; echo "create table t (id int);" > "$d/supabase/migrations/1.sql"; commit "$d"
expect "clean → 0" 0 destructive.sh "$d" "PASS"
sqlcase() {  # sqlcase <name> <rc> <sql> [pattern]
  newd "c-$1"; printf '%b\n' "$3" > "$d/supabase/migrations/1.sql"; commit "$d"; expect "$1" "$2" destructive.sh "$d" "${4:-}"
}
sqlcase "DROP TABLE → 1" 1 'drop table users;' 'drop-table'
sqlcase "DROP DATABASE → 1" 1 'DROP DATABASE x;' 'drop-database'
sqlcase "DROP COLUMN → 1" 1 'alter table t drop column c;' 'drop-column'
sqlcase "DROP SCHEMA → 1" 1 'drop schema s cascade;' 'drop-schema'
sqlcase "TRUNCATE TABLE → 1" 1 'truncate table t;' 'truncate-table'
sqlcase "bare TRUNCATE → 1" 1 'select 1;\ntruncate t restart identity;' 'truncate-bare'
sqlcase "multi-line DELETE FROM with no WHERE → 1" 1 'delete\n  from t\n;' 'delete-without-where'
sqlcase "DELETE with WHERE spanning lines → 0" 0 'delete from t\n where id = 1;' 'PASS'
sqlcase "DELETE in a \$\$ body → 1" 1 'create function f() returns void as $$\nbegin\n  delete from t;\nend $$ language plpgsql;' 'delete-without-where'
sqlcase "DELETE in a \$fn\$ body → 1" 1 'create function f() returns void as $fn$ begin delete from t; end $fn$ language plpgsql;' 'delete-without-where'
sqlcase "DROP inside an EXECUTE string → 1" 1 "do \$\$ begin execute 'drop table ' || quote_ident('x'); end \$\$;" 'drop-table'
sqlcase "DROP in a plain string with ; inside → 1" 1 "select 'a; drop table x';" 'drop-table'
sqlcase "commented-out DROP (line) → 0" 0 '-- drop table t;\nselect 1;' 'PASS'
sqlcase "commented-out DROP (block) → 0" 0 '/* drop table t;\n delete from x; */ select 1;' 'PASS'
sqlcase "unclosed quote → 2" 2 "select 'abc;\ndrop table t;" 'unclosed'
sqlcase "unclosed dollar quote → 2" 2 'do $$ begin null; end;' 'unclosed'
sqlcase "unclosed block comment → 2" 2 '/* never ends\nselect 1;' 'unclosed'
sqlcase "marker with reason on first line → 0" 0 'drop table t; -- destructive-ok: replaced by u' 'allowed by marker=1'
sqlcase "marker with reason on line above → 0" 0 '-- destructive-ok: replaced by u\ndrop table\n  t;' 'allowed by marker=1'
sqlcase "marker without reason → 1" 1 'drop table t; -- destructive-ok:' 'without a reason'
sqlcase "marker on previous code line does not cover next → 1" 1 'select 1; -- destructive-ok: x\ndrop table t;' 'drop-table'
newd c-sh; printf '#!/bin/sh\n# rm -rf /\ndocker volume rm data\n' > "$d/scripts.sh"; commit "$d"
expect "shell: docker volume rm → 1, commented rm -rf ignored" 1 destructive.sh "$d" "docker-volume-rm"
newd c-sh2; printf 'rm -rf /\n' > "$d/x.sh"; commit "$d"; expect "shell: rm -rf / → 1" 1 destructive.sh "$d" "rm-rf-root"
newd c-sh3; printf 'rm -rf /tmp/build\ngit push origin v1 --force\n' > "$d/x.sh"; commit "$d"; expect "shell: rm in a subdir and tag force-push → 0" 0 destructive.sh "$d" "PASS"
newd c-sh4; printf 'git push --force origin main\n' > "$d/x.sh"; commit "$d"; expect "shell: force push to main → 1" 1 destructive.sh "$d" "force-push"
newd c-sh5; printf '# destructive-ok: cleanup of the CI box\ndocker volume prune -f\n' > "$d/x.sh"; commit "$d"; expect "shell: marker on comment line above → 0" 0 destructive.sh "$d" "PASS"
# old cases
newd c-old; printf 'drop table t;\n' > "$d/supabase/migrations/1.sql"; mkdir "$d/platform-old-cases"
printf 'supabase/migrations/1.sql\t1\tlegacy migration, already applied\tdrop table t\n' > "$d/platform-old-cases/destructive.txt"; commit "$d"
expect "listed old case → 0" 0 destructive.sh "$d" "PASS"
printf 'drop table t;\n\nDROP TABLE   t;\n' > "$d/supabase/migrations/1.sql"; commit "$d"
expect "listed count 1 with 2 hits (second differs in case) → 1" 1 destructive.sh "$d" "drop-table"
printf 'drop table t;\ndrop table t;\n' > "$d/supabase/migrations/1.sql"; commit "$d"
expect "listed count 1 with 2 identical hits → 1" 1 destructive.sh "$d" "1 more than the 1 listed"
printf 'select 1;\n' > "$d/supabase/migrations/1.sql"; commit "$d"
expect "listed but gone → 0 and reported" 0 destructive.sh "$d" "no longer present"
printf 'supabase/migrations/1.sql\t1\t\tdrop table t\n' > "$d/platform-old-cases/destructive.txt"; printf 'drop table t;\n' > "$d/supabase/migrations/1.sql"; commit "$d"
expect "old case without reason → 1" 1 destructive.sh "$d" "without a reason"
newd c-none; rm -rf "$d/supabase"; echo hi > "$d/README.md"; commit "$d"
expect "no matching files → 2" 2 destructive.sh "$d" "0 files"
newd c-excl; mkdir -p "$d/fixtures"; echo "drop table t;" > "$d/fixtures/a.sql"; echo "select 1;" > "$d/supabase/migrations/1.sql"
cfg "$d" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce","exclude":[{"glob":"fixtures/**","reason":"test fixtures"}]},"build":{"mode":"off","reason":"x"}}}'; commit "$d"
expect "excluded glob with reason → 0, scope printed" 0 destructive.sh "$d" "exclude=\['fixtures/\*\*'\]"
newd c-narrow; echo "drop table t;" > "$d/supabase/migrations/1.sql"; echo "select 1;" > "$d/ok.sql"
cfg "$d" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce","paths":["ok.sql"]},"build":{"mode":"off","reason":"x"}}}'; commit "$d"
expect "narrowed paths are printed in the scope" 0 destructive.sh "$d" "paths=\['ok.sql'\] .*files matched=1"

echo "== C5 build"
bunlock() {  # create package.json + bun.lock in $1 with typescript
  ( cd "$1" && printf '{"name":"fx","private":true,"devDependencies":{"typescript":"5.6.3"}}\n' > package.json \
    && env -i PATH="$(dirname "$(bash "$CHECKS/fetch-tool.sh" bun "$T/tools")"):/usr/bin:/bin" HOME="$T/bunhome" bun install >/dev/null 2>&1 ); }
cfgb() { cfg "$1" "{\"version\":1,\"checks\":{\"secrets\":{\"mode\":\"enforce\"},\"destructive\":{\"mode\":\"enforce\"},\"build\":{\"mode\":\"enforce\",\"commands\":$2,\"projects\":$3,\"not_projects\":${4:-[]}}}}"; }
newb() { d=$(mkrepo "$1"); printf 'node_modules\n' > "$d/.gitignore"; bunlock "$d"; printf '{"compilerOptions":{"strict":true,"noEmit":true},"include":["src"]}\n' > "$d/tsconfig.json"; mkdir -p "$d/src"; echo 'export const a: number = 1;' > "$d/src/a.ts"; }
newb b0; cfgb "$d" '["true","test -d node_modules"]' '["tsconfig.json"]'; commit "$d"
expect "passing commands and typecheck → 0" 0 build.sh "$d" "PASS"
newb b1; cfgb "$d" '["true","false"]' '["tsconfig.json"]'; commit "$d"
expect "failing command → 1" 1 build.sh "$d" "command failed: false"
newb b2; mkdir -p "$d/pkg2/src"; echo 'export const b: number = "x";' > "$d/pkg2/src/b.ts"
printf '{"compilerOptions":{"strict":true,"noEmit":true},"include":["src"]}\n' > "$d/pkg2/tsconfig.json"
cfgb "$d" '["true"]' '["tsconfig.json","pkg2/tsconfig.json"]'; commit "$d"
expect "type error in a second project → 1" 1 build.sh "$d" "typecheck failed"
newb b3; mkdir -p "$d/pkg2"; printf '{}\n' > "$d/pkg2/tsconfig.json"; cfgb "$d" '["true"]' '["tsconfig.json"]'; commit "$d"
expect "unlisted tsconfig → 2" 2 build.sh "$d" "not named"
newb b3b; mkdir -p "$d/pkg2"; printf '{}\n' > "$d/pkg2/tsconfig.json"; cfgb "$d" '["true"]' '["tsconfig.json"]' '[{"path":"pkg2/tsconfig.json","reason":"generated stub"}]'; commit "$d"
expect "tsconfig in not_projects with reason → 0" 0 build.sh "$d" "PASS"
newb b4; mkdir -p "$d/sub/node_modules/x"; echo x > "$d/sub/node_modules/x/i.js"; cfgb "$d" '["true"]' '["tsconfig.json"]'; git -C "$d" add -A -f; git -C "$d" commit -q -m nm
expect "tracked node_modules → 1" 1 build.sh "$d" "tracked node_modules"
newb b5; cfgb "$d" '[]' '["tsconfig.json"]'; commit "$d"
expect "no commands → 2" 2 build.sh "$d" "commands"
newb b6; cfgb "$d" '["true"]' '["tsconfig.json"]'; echo '{"name":"fx","private":true,"devDependencies":{"typescript":"5.6.2"}}' > "$d/package.json"; commit "$d"
expect "lockfile out of date → 1 with fix message" 1 build.sh "$d" "lockfile out of date"
newb b7; cfgb "$d" '["test ! -e leftover"]' '["tsconfig.json"]'; mkdir -p "$d/deep/node_modules/y"; echo 1 > "$d/deep/node_modules/y/z"; commit "$d"
expect "leftover untracked node_modules is removed before install → 0" 0 build.sh "$d" "PASS"
newb b8; cfgb "$d" '["true"]' '["tsconfig.json"]'; rm "$d/bun.lock"; commit "$d"
expect "no lockfile → 2" 2 build.sh "$d" "bun.lock"
newb b9; cfgb "$d" '["true"]' '["tsconfig.json"]'; python3 -I -c 'import json,sys;p=sys.argv[1]+"/platform.config.json";c=json.load(open(p));c["checks"]["build"]["node"]="1.2.3";json.dump(c,open(p,"w"))' "$d"; commit "$d"
expect "unpinned node version in config → 2" 2 build.sh "$d" "not pinned"

newb b10; rm "$d/tsconfig.json"; printf '{"files":[],"references":[{"path":"./tsconfig.app.json"}]}\n' > "$d/tsconfig.json"
printf '{"compilerOptions":{"strict":true,"composite":true,"noEmit":false,"outDir":"dist"},"include":["src"]}\n' > "$d/tsconfig.app.json"; echo 'export const a: number = "x";' > "$d/src/a.ts"
cfgb "$d" '["true"]' '["tsconfig.json"]' '[{"path":"tsconfig.app.json","reason":"covered through references"}]'; commit "$d"
expect "solution tsconfig with references: error in referenced project → 1 (plain --noEmit would pass)" 1 build.sh "$d" "tsc -b"

echo "== C5 tests that test nothing (T17)"
# vitest fixtures: exact vitest 3.2.4 (the lowest tested), node environment. Installed through the shared bun cache.
newv() {  # newv <name> -> repo with typescript + vitest, one passing test file src/a.test.ts
  d=$(mkrepo "$1"); printf 'node_modules\n' > "$d/.gitignore"
  printf '{"name":"fx","private":true,"devDependencies":{"typescript":"5.6.3","vitest":"3.2.4"}}\n' > "$d/package.json"
  ( cd "$d" && env -i PATH="$(dirname "$(bash "$CHECKS/fetch-tool.sh" bun "$T/tools")"):/usr/bin:/bin" HOME="$T/bunhome" bun install >/dev/null 2>&1 )
  printf '{"compilerOptions":{"strict":true,"noEmit":true,"skipLibCheck":true,"target":"ES2022","module":"ESNext","moduleResolution":"bundler"},"include":["src"]}\n' > "$d/tsconfig.json"
  mkdir -p "$d/src"; echo 'export const a: number = 1;' > "$d/src/a.ts"
  printf "import {test, expect} from 'vitest';\nimport {a} from './a';\ntest('a is 1', () => { expect(a).toBe(1); });\n" > "$d/src/a.test.ts"
}
cfgt() {  # cfgt <repo> <tests-json or ""> : build enforce, tests key in the policy
  local t=""; [ -z "$2" ] || t=",\"tests\":$2"
  cfg "$1" "{\"version\":1,\"checks\":{\"secrets\":{\"mode\":\"enforce\"},\"destructive\":{\"mode\":\"enforce\"},\"build\":{\"mode\":\"enforce\",\"commands\":[\"true\"],\"projects\":[\"tsconfig.json\"]$t}}}"
}
VT='{"runner":"vitest"}'
newv t0; cfgt "$d" "$VT"; commit "$d"
expect "T17 one test with one real expect → 0, PASS line says none empty / none without an assertion" 0 build.sh "$d" "PASS.*none empty, none without an assertion.*not checked: whether tests catch breaks"
newv t1; printf "import {test} from 'vitest';\ntest('x', () => { 1 + 1; });\n" > "$d/src/b.test.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 a test with no assertion → 1" 1 build.sh "$d" "tests: vitest run failed"
newv t2; printf "import {test, expect} from 'vitest';\ntest('x', () => { expect.assertions(0); });\n" > "$d/src/a.test.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 expect.assertions(0) only → 1" 1 build.sh "$d" "tests: vitest run failed"
newv t3; printf "import {test, expect} from 'vitest';\ntest.skip('x', () => { expect(1).toBe(1); });\ntest.todo('y');\n" > "$d/src/a.test.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 every test skipped or todo → 1" 1 build.sh "$d" "no test passed"
newv t4; rm "$d/src/a.test.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 no test files → 1" 1 build.sh "$d" "tests: vitest run failed"
newv t5; printf "import {test, expect} from 'vitest';\ntest.only('x', () => { expect(1).toBe(1); });\n" > "$d/src/a.test.ts"
printf "import {defineConfig} from 'vitest/config';\nexport default defineConfig({test:{allowOnly:true}});\n" > "$d/vitest.config.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 .only with allowOnly: true in the repo's config → 1" 1 build.sh "$d" "tests: vitest run failed"
newv t6; printf "import {test} from 'vitest';\ntest('x', () => {});\n" > "$d/src/a.test.ts"
printf "import {defineConfig} from 'vitest/config';\nexport default defineConfig({test:{passWithNoTests:true,expect:{requireAssertions:false}}});\n" > "$d/vitest.config.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 repo config requireAssertions:false + passWithNoTests, no assertion → 1" 1 build.sh "$d" "tests: vitest run failed"
newv t6b; rm "$d/src/a.test.ts"
printf "import {defineConfig} from 'vitest/config';\nexport default defineConfig({test:{passWithNoTests:true}});\n" > "$d/vitest.config.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 repo config passWithNoTests, no test files → 1" 1 build.sh "$d" "tests: vitest run failed"
newv t7; printf "import {test} from 'vitest';\ntest.fails('x', () => {});\ntest('y', async () => { const {expect} = await import('vitest'); expect(1).toBe(1); });\n" > "$d/src/a.test.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 test.fails with no assertion → 1" 1 build.sh "$d" "test.fails"
newv t8; printf "process.exit(0);\n" > "$d/vitest.config.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 process.exit(0) in vitest.config.ts (reporter never runs) → 2" 2 build.sh "$d" "reporter did not report"
newv t9; cfgt "$d" '{"runner":"jest"}'; commit "$d"
expect "T17 runner jest → 2" 2 build.sh "$d" "runner .jest. is not supported"
newb t10; cfgt "$d" "$VT"; commit "$d"
expect "T17 vitest absent from the lockfile → 2" 2 build.sh "$d" "vitest is not installed"
newv t11; cfgt "$d" '{"runner":"none","reason":"no tests yet"}'; commit "$d"
expect "T17 runner none with reason → 0, PASS line says why" 0 build.sh "$d" "tests: not checked, runner none: no tests yet"
newv t12; cfgt "$d" '{"runner":"none"}'; commit "$d"
expect "T17 runner none without a reason → 2" 2 build.sh "$d" "reason"
newv t13; cfgt "$d" ""; commit "$d"
expect "T17 tests key missing → 0, PASS line says not configured" 0 build.sh "$d" "tests: not configured"
newv t14; printf "import {test} from 'vitest';\ntest('x', () => {});\n" > "$d/src/b.test.ts"; cfgt "$d" ""; commit "$d"
cp "$d/platform.config.json" "$T/t14.base.json"; mkdir -p "$T/t14pol"; cp "$T/t14.base.json" "$T/t14pol/platform.config.json"
python3 -I -c 'import json,sys;p=sys.argv[1]+"/platform.config.json";c=json.load(open(p));c["checks"]["build"]["tests"]={"runner":"none","reason":"branch opt-out"};json.dump(c,open(p,"w"))' "$d"; commit "$d"
out=$(bash "$CHECKS/build.sh" "$d" --policy-dir "$T/t14pol" 2>&1); rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -q "tests: not configured" && ok "T17 tests key only on the branch, not in the policy dir → not configured (branch cannot opt out or in)" || { bad "T17 policy-dir tests key (rc=$rc)"; printf '%s\n' "$out" | tail -4; }
newv t15; printf "import {test, expect} from 'vitest';\ntest('x', () => { expect(1).toBe(1); });\n" > "$d/src/a.test.ts"
python3 -I -c 'import json,sys;p=sys.argv[1]+"/package.json";c=json.load(open(p));c["scripts"]={"test":"vitest run --passWithNoTests"};json.dump(c,open(p,"w"))' "$d"; cfgt "$d" "$VT"; commit "$d"
expect "T17 the repo's own passWithNoTests script is not what runs: check-owned run → 0" 0 build.sh "$d" "run tests: vitest run --expect.requireAssertions --passWithNoTests=false"
# the reporter file is verified like the tools: change it after it is written, via a typecheck-time tsconfig hook is not possible,
# so test verify_tools' reporter rule through a stub that rewrites the file when node (the first tool use) is called.
newv t16; cfgt "$d" "$VT"; commit "$d"
stub="$T/t16stub"; mkdir -p "$stub"; cp "$CHECKS/build.sh" "$stub/build.sh"; cp -R "$CHECKS/lib" "$stub/lib"
for f in "$CHECKS"/*.py "$CHECKS"/*.sh "$CHECKS/tools.tsv"; do [ -e "$stub/$(basename "$f")" ] || cp "$f" "$stub/"; done
perl -0pi -e 's/(    verify_tools\n    run node "\$VITEST_JS")/    echo tampered >> "\$TOOLDIR\/c5\/reporter.mjs"\n$1/' "$stub/build.sh"; grep -q tampered "$stub/build.sh" || bad "T17 stub edit did not apply"
out=$(bash "$stub/build.sh" "$d" 2>&1); rc=$?
[ $rc -eq 2 ] && printf '%s' "$out" | grep -q "reporter changed during the run" && ok "T17 reporter file changed before the run → 2" || { bad "T17 reporter tamper (rc=$rc)"; printf '%s\n' "$out" | tail -4; }

echo "== C5 fix round (T17 v1.2): projects, reporter API"
ZT="import {test} from 'vitest';\ntest('x', () => { 1 + 1; });\n"
newv p1; printf "$ZT" > "$d/src/b.test.ts"
printf "import {defineConfig} from 'vitest/config';\nexport default defineConfig({test:{projects:[{test:{name:'app'}}]}});\n" > "$d/vitest.config.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 test.projects, plain project, zero-assertion test → 1" 1 build.sh "$d" "tests: vitest run failed"
newv p2; printf "$ZT" > "$d/src/b.test.ts"
printf "import {defineConfig} from 'vitest/config';\nexport default defineConfig({test:{projects:[{test:{name:'app',expect:{requireAssertions:false}}}]}});\n" > "$d/vitest.config.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 test.projects, project requireAssertions:false, zero-assertion test → 1" 1 build.sh "$d" "tests: vitest run failed"
newv p3; printf "$ZT" > "$d/src/b.test.ts"
printf "import {defineConfig} from 'vitest/config';\nexport default defineConfig({test:{expect:{requireAssertions:false},projects:[{extends:true,test:{name:'app'}}]}});\n" > "$d/vitest.config.ts"; cfgt "$d" "$VT"; commit "$d"
expect "T17 test.projects extends:true, root requireAssertions:false, zero-assertion test → 1" 1 build.sh "$d" "tests: vitest run failed"
newv p4; cfgt "$d" "$VT"; commit "$d"
stub="$T/p4stub"; mkdir -p "$stub"; cp "$CHECKS/build.sh" "$stub/build.sh"; cp -R "$CHECKS/lib" "$stub/lib"
for f in "$CHECKS"/*.py "$CHECKS"/*.sh "$CHECKS/tools.tsv"; do [ -e "$stub/$(basename "$f")" ] || cp "$f" "$stub/"; done
perl -0pi -e "s/typeof t\.options\.mode !== 'string'/true/" "$stub/build.sh"; grep -q "if (!t.options || true)" "$stub/build.sh" || bad "T17 p4 stub edit did not apply"
out=$(bash "$stub/build.sh" "$d" 2>&1); rc=$?
[ $rc -eq 2 ] && printf '%s' "$out" | grep -q "reporter API not recognised" && ok "T17 test object without options.mode → 2 (reporter API not recognised)" || { bad "T17 reporter API guard (rc=$rc)"; printf '%s\n' "$out" | tail -4; }

echo "== round 2: false greens from the fresh review (each was a probe; written before the fixes)"
tok_repo() {  # tok_repo <name> -> repo with a committed token (and the fingerprint in $FP)
  d=$(mkrepo "$1"); cfg "$d" "$CFG_ALL"; echo "token = $TOKEN" > "$d/leak.txt"; mkdir -p "$d/src"; commit "$d" leak
  FP=$(cd "$d" && "$GL" git . --config "$CHECKS/gitleaks-default.toml" --log-opts HEAD --exit-code 0 --no-banner --report-format json --report-path "$T/r2.json" >/dev/null 2>&1; python3 -I -c 'import json;print(json.load(open("'"$T"'/r2.json"))[0]["Fingerprint"])')
}
# F1: .gitattributes must not reduce what is scanned
tok_repo r1; echo '* -diff' > "$d/.gitattributes"; commit "$d" attrs
expect "F1 .gitattributes '* -diff' added later → still 1" 1 secrets.sh "$d" "secrets found"
d=$(mkrepo r1c); cfg "$d" "$CFG_ALL"; mkdir -p "$d/src"; echo 'src/config.ts binary' > "$d/.gitattributes"; commit "$d" a
echo "token = $TOKEN" > "$d/src/config.ts"; commit "$d" b
expect "F1 secret in a file marked binary → 1" 1 secrets.sh "$d" "secrets found"
d=$(mkrepo r1d); cfg "$d" "$CFG_ALL"; echo a > "$d/a"; commit "$d" a; echo b > "$d/a"; commit "$d" b; echo c > "$d/a"; commit "$d" c
expect "F1 pass line prints gitleaks' own commit count" 0 secrets.sh "$d" "gitleaks scanned 3 commits of 3"
# F2: content added in a merge commit
d=$(mkrepo r2); cfg "$d" "$CFG_ALL"; echo a > "$d/a"; commit "$d" base
git_ "$d" checkout -q -b side; echo s > "$d/s"; commit "$d" side; git_ "$d" checkout -q main; echo m > "$d/m"; commit "$d" main
git_ "$d" merge -q --no-commit --no-ff side >/dev/null 2>&1; echo "token = $TOKEN" > "$d/evil.txt"; git_ "$d" add -A; git_ "$d" commit -q -m merge
expect "F2 secret first added in a merge commit → 1" 1 secrets.sh "$d" "secrets found"
d=$(mkrepo r2c); cfg "$d" "$CFG_ALL"; echo a > "$d/a"; commit "$d" base
git_ "$d" checkout -q -b side; echo s > "$d/s"; commit "$d" side; git_ "$d" checkout -q main; echo m > "$d/m"; commit "$d" main
git_ "$d" merge -q --no-ff -m merge side >/dev/null 2>&1
expect "F2 clean history with a merge → 0 (counts agree)" 0 secrets.sh "$d" "gitleaks scanned 4 commits of 4"
# F7: a .gitleaksignore in the working directory must not be obeyed
tok_repo r7; mkdir -p "$T/wd7"; printf '%s\n' "$FP" > "$T/wd7/.gitleaksignore"
out=$(cd "$T/wd7" && bash "$CHECKS/secrets.sh" "$d" 2>&1); rc=$?
[ $rc -eq 1 ] && ok "F7 bare fingerprint in the caller's working directory is not obeyed → 1" || { bad "F7 working-directory ignore file (rc=$rc)"; printf '%s\n' "$out" | tail -3; }

# F3: commands must not eat each other's stdin
newb r3; cfgb "$d" '["cat >/dev/null","false"]' '["tsconfig.json"]'; commit "$d"
expect "F3 first command reads stdin, second fails → 1" 1 build.sh "$d" "command failed: false"
newb r3b; cfgb "$d" '["cat >/dev/null","true"]' '["tsconfig.json"]'; commit "$d"
expect "F3 pass line counts both commands" 0 build.sh "$d" "2 commands"
# F4: scripts, noCheck, ts-nocheck, version
newb r4; echo 'export const a: number = "x";' > "$d/src/a.ts"
python3 -I -c 'import json,sys;p=sys.argv[1]+"/package.json";c=json.load(open(p));c["scripts"]={"postinstall":"printf \"process.exit(0)\" > node_modules/typescript/bin/tsc"};json.dump(c,open(p,"w"))' "$d"
cfgb "$d" '["true"]' '["tsconfig.json"]'; commit "$d"
expect "F4 postinstall overwriting tsc must not make a type error pass → 1" 1 build.sh "$d" "typecheck failed"
newb r4b; echo 'export const a: number = "x";' > "$d/src/a.ts"
printf '{"compilerOptions":{"strict":true,"noEmit":true,"noCheck":true},"include":["src"]}\n' > "$d/tsconfig.json"; cfgb "$d" '["true"]' '["tsconfig.json"]'; commit "$d"
expect "F4 noCheck in a listed project → 1" 1 build.sh "$d" "noCheck"
newb r4c; echo 'export const a: number = "x";' > "$d/src/a.ts"
printf '{"compilerOptions":{"noCheck":true}}\n' > "$d/base.json"; printf '{"extends":"./base.json","compilerOptions":{"strict":true,"noEmit":true},"include":["src"]}\n' > "$d/tsconfig.json"
cfgb "$d" '["true"]' '["tsconfig.json"]' '[{"path":"base.json","reason":"x"}]'; commit "$d"
expect "F4 noCheck in an extended config → 1" 1 build.sh "$d" "noCheck"
newb r4d; printf '{"files":[],"references":[{"path":"./tsconfig.app.json"}]}\n' > "$d/tsconfig.json"
printf '{"compilerOptions":{"strict":true,"composite":true,"noCheck":true,"outDir":"dist"},"include":["src"]}\n' > "$d/tsconfig.app.json"
cfgb "$d" '["true"]' '["tsconfig.json"]' '[{"path":"tsconfig.app.json","reason":"referenced"}]'; commit "$d"
expect "F4 noCheck in a referenced project → 1" 1 build.sh "$d" "noCheck"
newb r4e; printf '// @ts-nocheck\nexport const a: number = "x";\n' > "$d/src/a.ts"; cfgb "$d" '["true"]' '["tsconfig.json"]'; commit "$d"
expect "F4 @ts-nocheck files are counted and listed" 0 build.sh "$d" "@ts-nocheck.*1 file.*src/a.ts|src/a.ts"
expect "F4 resolved typescript version and path are printed" 0 build.sh "$d" "typescript 5\.6\.3 .*node_modules/typescript"
# F11: unclosed /* in a tsconfig
newb r11; printf '{ /* never closed\n"compilerOptions":{}}\n' > "$d/tsconfig.json"; cfgb "$d" '["true"]' '["tsconfig.json"]'; commit "$d"
perl -e 'alarm 40; exec @ARGV' bash "$CHECKS/build.sh" "$d" >"$T/r11.out" 2>&1; rc=$?
pkill -f "build-projects.py $d" 2>/dev/null   # a hung child must not outlive the test
[ $rc -eq 2 ] && ok "F11 unclosed /* in a tsconfig → 2, no hang" || { bad "F11 (rc=$rc; 142 = hang)"; }

# F5: symlinks
newd r5; echo "select 1;" > "$d/supabase/migrations/1.sql"; mkdir -p "$d/docs"; echo "drop table users;" > "$d/docs/notes.txt"
ln -s ../../docs/notes.txt "$d/supabase/migrations/2.sql"; commit "$d"
expect "F5 symlink to a file inside the repo is scanned through its target → 1" 1 destructive.sh "$d" "drop-table"
newd r5b; echo "select 1;" > "$d/supabase/migrations/1.sql"; echo "drop table users;" > "$T/outside.txt"; ln -s "$T/outside.txt" "$d/supabase/migrations/2.sql"; commit "$d"
expect "F5 symlink pointing outside the repo → 2" 2 destructive.sh "$d" "outside the repo"
# F6: forms the first patterns missed
sqlcase "F6 TRUNCATE in a DO body → 1" 1 'do $$ begin truncate users; end $$;' 'truncate'
sqlcase "F6 TRUNCATE in an EXECUTE string in a DO body → 1" 1 "do \$\$ begin execute 'truncate users'; end \$\$;" 'truncate'
sqlcase "F6 TRUNCATE of a name starting with _ → 1" 1 'truncate _audit;' 'truncate'
sqlcase "F6 ALTER TABLE DROP col (no COLUMN) → 1" 1 'alter table t drop c;' 'drop-column'
sqlcase "F6 ALTER TABLE DROP IF EXISTS col → 1" 1 'alter table t drop if exists c;' 'drop-column'
sqlcase "F6 ALTER TABLE ONLY schema.t DROP col → 1" 1 'alter table only public.t drop c, add d int;' 'drop-column'
sqlcase "F6 DROP CONSTRAINT is not a column drop → 0" 0 'alter table t drop constraint k;' 'PASS'
sqlcase "F6 ALTER COLUMN DROP DEFAULT / NOT NULL → 0" 0 'alter table t alter column c drop default, alter column d drop not null;' 'PASS'
sqlcase "F6 trigger 'BEFORE TRUNCATE ON' and GRANT TRUNCATE are not truncations → 0" 0 'create trigger x before truncate on t for each statement execute function f();\ngrant truncate on t to r;' 'PASS'
sqlcase "F6 DELETE with WHERE only inside a CTE → 1" 1 'with x as (select 1 where true) delete from users;' 'delete-without-where'
sqlcase "F6 DELETE with WHERE only in RETURNING → 1" 1 "delete from users returning 'where';" 'delete-without-where'
sqlcase "F6 DELETE USING with its own WHERE → 0" 0 'delete from t using u where t.id = u.id;' 'PASS'
sqlcase "F6 limits (dynamic SQL) are stated in the output" 0 'select 1;' 'not detected'
# F8: shell line mode
newd r8a; printf 'git push origin main \\\n  --force\n' > "$d/x.sh"; commit "$d"; expect "F8 backslash-continued force push → 1" 1 destructive.sh "$d" "force-push"
newd r8b; printf 'rm -rf \\\n  /\n' > "$d/x.sh"; commit "$d"; expect "F8 backslash-continued rm -rf / → 1" 1 destructive.sh "$d" "rm-rf-root"
newd r8c; printf 'rm --recursive --force /\n' > "$d/x.sh"; commit "$d"; expect "F8 long options rm → 1" 1 destructive.sh "$d" "rm-rf-root"
newd r8d; printf 'psql "$DB" -c "TRUNCATE users"\n' > "$d/x.sh"; commit "$d"; expect "F8 TRUNCATE inside quoted SQL in shell → 1" 1 destructive.sh "$d" "truncate"
newd r8e; printf 'echo "destructive-ok: x"; docker volume rm data\n' > "$d/x.sh"; commit "$d"; expect "F8 marker outside a # comment does not allow → 1" 1 destructive.sh "$d" "docker-volume-rm"
newd r8f; printf 'docker volume rm data # destructive-ok: scratch volume\n' > "$d/x.sh"; commit "$d"; expect "F8 marker in a trailing # comment allows → 0" 0 destructive.sh "$d" "PASS"
# T27: podman and compose-down patterns: one red case and one green near-miss each
newd pd0r; printf '%s\n' 'podman system prune -a -f' > "$d/x.sh"; commit "$d"; expect "shell: podman system prune -a → 1" 1 destructive.sh "$d" "destructive"
newd pd0g; printf '%s\n' 'podman system prune -f' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'podman system prune -f' → 0" 0 destructive.sh "$d" "PASS"
newd pd1r; printf '%s\n' 'podman system reset -f' > "$d/x.sh"; commit "$d"; expect "shell: podman system reset → 1" 1 destructive.sh "$d" "destructive"
newd pd1g; printf '%s\n' 'podman system info' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'podman system info' → 0" 0 destructive.sh "$d" "PASS"
newd pd2r; printf '%s\n' 'podman volume rm data' > "$d/x.sh"; commit "$d"; expect "shell: podman volume rm → 1" 1 destructive.sh "$d" "destructive"
newd pd2g; printf '%s\n' 'podman volume ls' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'podman volume ls' → 0" 0 destructive.sh "$d" "PASS"
newd pd3r; printf '%s\n' 'podman volume prune -f' > "$d/x.sh"; commit "$d"; expect "shell: podman volume prune → 1" 1 destructive.sh "$d" "destructive"
newd pd3g; printf '%s\n' 'podman volume inspect data' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'podman volume inspect data' → 0" 0 destructive.sh "$d" "PASS"
newd pd4r; printf '%s\n' 'docker compose down -v' > "$d/x.sh"; commit "$d"; expect "shell: docker compose down -v → 1" 1 destructive.sh "$d" "destructive"
newd pd4g; printf '%s\n' 'docker compose down' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'docker compose down' → 0" 0 destructive.sh "$d" "PASS"
newd pd5r; printf '%s\n' 'docker compose -f a.yml down --remove-orphans --volumes' > "$d/x.sh"; commit "$d"; expect "shell: docker compose down --volumes → 1" 1 destructive.sh "$d" "destructive"
newd pd5g; printf '%s\n' 'docker compose -f a.yml down --remove-orphans' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'docker compose -f a.yml down --remove-orphans' → 0" 0 destructive.sh "$d" "PASS"
newd pd6r; printf '%s\n' 'docker-compose down -v' > "$d/x.sh"; commit "$d"; expect "shell: docker-compose down -v → 1" 1 destructive.sh "$d" "destructive"
newd pd6g; printf '%s\n' 'docker-compose down' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'docker-compose down' → 0" 0 destructive.sh "$d" "PASS"
newd pd7r; printf '%s\n' 'podman compose down -v' > "$d/x.sh"; commit "$d"; expect "shell: podman compose down -v → 1" 1 destructive.sh "$d" "destructive"
newd pd7g; printf '%s\n' 'podman compose down' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'podman compose down' → 0" 0 destructive.sh "$d" "PASS"
newd pd8r; printf '%s\n' 'podman compose down --volumes' > "$d/x.sh"; commit "$d"; expect "shell: podman compose down --volumes → 1" 1 destructive.sh "$d" "destructive"
newd pd8g; printf '%s\n' 'podman compose up -d' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'podman compose up -d' → 0" 0 destructive.sh "$d" "PASS"
newd pd9r; printf '%s\n' 'podman-compose down -v' > "$d/x.sh"; commit "$d"; expect "shell: podman-compose down -v → 1" 1 destructive.sh "$d" "destructive"
newd pd9g; printf '%s\n' 'podman-compose down' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'podman-compose down' → 0" 0 destructive.sh "$d" "PASS"
# T27 fix 1: same red/green edges as the shell eval
newd fx0r; printf '%s\n' '"db:reset": "docker compose down -v",' > "$d/x.sh"; commit "$d"; expect "shell: json-script → 1" 1 destructive.sh "$d" "destructive"
newd fx1r; printf '%s\n' 'sh -c '\''podman compose down --volumes'\''' > "$d/x.sh"; commit "$d"; expect "shell: sh-c → 1" 1 destructive.sh "$d" "destructive"
newd fx2r; printf '%s\n' '$(docker compose down -v)' > "$d/x.sh"; commit "$d"; expect "shell: subshell → 1" 1 destructive.sh "$d" "destructive"
newd fx3r; printf '%s\n' 'docker compose down -fv' > "$d/x.sh"; commit "$d"; expect "shell: combined-fv → 1" 1 destructive.sh "$d" "destructive"
newd fx4r; printf '%s\n' 'docker compose down -vt 0' > "$d/x.sh"; commit "$d"; expect "shell: combined-vt → 1" 1 destructive.sh "$d" "destructive"
newd fx5g; printf '%s\n' 'docker compose down && ls -v' > "$d/x.sh"; commit "$d"; expect "shell: near-miss 'docker compose down && ls -v' → 0" 0 destructive.sh "$d" "PASS"
# F9
newd r9; echo "select 1;" > "$d/supabase/migrations/1.sql"; mkdir -p "$d/db"; echo "drop table t;" > "$d/db/seed.SQL"; commit "$d"
expect "F9 upper-case .SQL extension is matched → 1" 1 destructive.sh "$d" "drop-table"
# F12
d=$(mkrepo r12); cfg "$d" '{"version":true,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}'
V "$d" >/dev/null 2>&1; [ $? -eq 2 ] && ok "F12 version true → 2" || bad "F12 version true → 2"
printf '{"version":1,"checks":{"secrets":{"mode":"enforce","mode":"off","reason":"dup"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"}}}' > "$d/platform.config.json"
V "$d" >/dev/null 2>&1; [ $? -eq 2 ] && ok "F12 duplicate keys → 2" || bad "F12 duplicate keys → 2"

echo "== round 3 (brief v5): only the items of the second review"
# R2-1: noCheck through an extends that resolves via a package's exports
newb r21; echo 'export const a: number = "x";' > "$d/src/a.ts"; mkdir -p "$d/cfgpkg"
printf '{"name":"cfgpkg","version":"1.0.0","exports":{".":"./off.json"}}\n' > "$d/cfgpkg/package.json"; printf '{"compilerOptions":{"noCheck":true}}\n' > "$d/cfgpkg/off.json"
printf '{"name":"fx","private":true,"devDependencies":{"typescript":"5.6.3","cfgpkg":"file:./cfgpkg"}}\n' > "$d/package.json"
( cd "$d" && env -i PATH="$(dirname "$(bash "$CHECKS/fetch-tool.sh" bun "$T/tools")"):/usr/bin:/bin" HOME="$T/bunhome" bun install >/dev/null 2>&1 )
printf '{"extends":"cfgpkg","compilerOptions":{"strict":true,"noEmit":true},"include":["src"]}\n' > "$d/tsconfig.json"
cfgb "$d" '["true"]' '["tsconfig.json"]'; commit "$d"
expect "R2-1 noCheck via an extends resolved through package exports → 1" 1 build.sh "$d" "noCheck"
newb r21b; printf '{"compilerOptions":{"noCheck":true}}\n' > "$d/base.json"; printf '{"extends":"./base.json","compilerOptions":{"strict":true,"noEmit":true},"include":["src"]}\n' > "$d/tsconfig.json"
cfgb "$d" '["true"]' '["tsconfig.json"]' '[{"path":"base.json","reason":"x"}]'; commit "$d"
expect "R2-1 control: noCheck via a relative extends → 1" 1 build.sh "$d" "noCheck"
newb r21c; printf '{"extends":"./missing.json","compilerOptions":{"strict":true,"noEmit":true},"include":["src"]}\n' > "$d/tsconfig.json"
cfgb "$d" '["true"]' '["tsconfig.json"]'; commit "$d"
expect "R2-1 --showConfig failing (extends cannot be resolved) → 2" 2 build.sh "$d" "showConfig|could not read"
# R2-2: a WHERE after the closing ) of a CTE is not the DELETE's own
sqlcase "R2-2 data-modifying CTE, WHERE only in the outer select → 1" 1 'with d as (delete from users) select 1 where true;' 'delete-without-where'
sqlcase "R2-2 control: DELETE in a CTE with its own WHERE → 0" 0 'with d as (delete from users where id = 1) select 1;' 'PASS'
newd r22a; printf 'psql -c "delete from users; select 1 where true"\n' > "$d/x.sh"; commit "$d"; expect "R2-2 shell: WHERE after ; inside the quoted SQL → 1" 1 destructive.sh "$d" "delete-without-where"
newd r22b; printf "psql -c 'delete from users' -c 'select 1 where true'\n" > "$d/x.sh"; commit "$d"; expect "R2-2 shell: WHERE in the next -c → 1" 1 destructive.sh "$d" "delete-without-where"
newd r22c; printf 'psql -c "delete from users where id = 1"\n' > "$d/x.sh"; commit "$d"; expect "R2-2 shell control: own WHERE → 0" 0 destructive.sh "$d" "PASS"
# count rule: gitleaks that prints no count
mkdir -p "$T/stubtools/gitleaks-8.30.1"; printf '#!/bin/sh\nexit 0\n' > "$T/stubtools/gitleaks-8.30.1/gitleaks"; chmod +x "$T/stubtools/gitleaks-8.30.1/gitleaks"; : > "$T/stubtools/gitleaks-8.30.1/.verified"
d=$(mkrepo r23); cfg "$d" "$CFG_ALL"; echo a > "$d/a"; commit "$d"
out=$(CHECKS_TOOLS_DIR="$T/stubtools" bash "$CHECKS/secrets.sh" "$d" 2>&1); rc=$?
[ $rc -eq 2 ] && ok "count: gitleaks printing no count → 2" || { bad "count: gitleaks printing no count (rc=$rc)"; printf '%s\n' "$out" | tail -3; }
d=$(mkrepo r23b); cfg "$d" "$CFG_ALL"; git_ "$d" commit -q --allow-empty -m empty
out=$(CHECKS_TOOLS_DIR="$T/stubtools" bash "$CHECKS/secrets.sh" "$d" 2>&1); rc=$?
[ $rc -eq 2 ] && ok "count: nothing counted by anyone (no commit adds content) → 2" || { bad "count: both counts empty/zero (rc=$rc)"; printf '%s\n' "$out" | tail -3; }
# limits are stated in plain words
d=$(mkrepo r24); cfg "$d" "$CFG_ALL"; echo a > "$d/a"; commit "$d"
expect "limits: C1 says binary content (NUL byte, UTF-16) is not scanned" 0 secrets.sh "$d" "limits:.*binary.*NUL.*UTF-16"
newd r24b; echo "select 1;" > "$d/supabase/migrations/1.sql"; commit "$d"
expect "limits: C2 states the remaining text-scan limits" 0 destructive.sh "$d" "limits:.*double-quoted.*(--|rm -rf)"

echo; echo "checks: $PASS passed, $FAILN failed"
[ "$FAILN" -eq 0 ]
