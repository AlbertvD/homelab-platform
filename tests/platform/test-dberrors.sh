#!/usr/bin/env bash
# Self-tests for C6 "database errors may not be ignored" (checks/dberrors.sh, dberrors.py, dberrors.cjs) and its
# config in validate-config.py. Real scripts on fixture repos in a temp dir. The check installs the fixture's
# packages (typescript and @supabase/supabase-js, frozen lockfile, --ignore-scripts) with the pinned bun, so this
# test needs the network, as the C5 tests do.
# Plants are grouped per repo: every plant is one file src/pNN.ts whose flagged statement is on line 3, so the case
# "pNN is found" is a check on the output line "src/pNN.ts:3: [form]", and a plant that is missed shows as a failure of
# its own case. Clean cases live in one repo that must pass with an exact site count (a clean case that is not a site
# at all would pass for the wrong reason).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"
source "$HERE/lib/testlib.sh"
export CHECKS_TOOLS_DIR="$T/tools"   # one download per test run
TS_VER=5.6.3; SB_VER=2.104.0

BUNBIN="$(bash "$CHECKS/fetch-tool.sh" bun "$T/tools")" || { echo "cannot fetch the pinned bun"; exit 2; }
bun_() { ( cd "$1" && shift && env -i PATH="$(dirname "$BUNBIN"):/usr/bin:/bin" HOME="$T/bunhome" "$@" ); }

# a template: package.json + bun.lock with typescript and supabase-js, copied into every fixture
mkdir -p "$T/tpl"; printf '{"name":"fx","private":true,"devDependencies":{"typescript":"%s","@supabase/supabase-js":"%s"}}\n' "$TS_VER" "$SB_VER" > "$T/tpl/package.json"
bun_ "$T/tpl" bun install >/dev/null 2>&1 || { echo "cannot create the fixture lockfile (network?)"; exit 2; }
mkdir -p "$T/tpl-ts"; printf '{"name":"fx","private":true,"devDependencies":{"typescript":"%s"}}\n' "$TS_VER" > "$T/tpl-ts/package.json"
bun_ "$T/tpl-ts" bun install >/dev/null 2>&1 || { echo "cannot create the typescript-only lockfile"; exit 2; }
mkdir -p "$T/tpl-sb"; printf '{"name":"fx","private":true,"dependencies":{"@supabase/supabase-js":"%s"}}\n' "$SB_VER" > "$T/tpl-sb/package.json"
bun_ "$T/tpl-sb" bun install >/dev/null 2>&1 || { echo "cannot create the supabase-only lockfile"; exit 2; }

TSC_PLAIN='{"compilerOptions":{"strict":true,"noEmit":true,"skipLibCheck":true,"target":"ES2022","module":"ESNext","moduleResolution":"bundler","lib":["ES2022","DOM"]},"include":["src"]}'
DB_TS="import { createClient } from '@supabase/supabase-js';
export const supabase = createClient('http://localhost:54321', 'anon-key');
export declare function use(...a: unknown[]): void;
export declare function toast(m: string): void;
export declare function onFail(e: unknown): void;
export declare function unwrap<T>(r: T): T;
export declare function setLoading(b: boolean): void;
export declare const log: { error(e: unknown): void };"

# mkfx <name> [template] -> a git repo with the template's package.json and bun.lock, a tsconfig and src/db.ts
mkfx() {
  local d tpl="${2:-tpl}"; d=$(mkrepo "$1"); printf 'node_modules\n' > "$d/.gitignore"
  cp "$T/$tpl/package.json" "$T/$tpl/bun.lock" "$d/"; printf '%s\n' "$TSC_PLAIN" > "$d/tsconfig.json"
  mkdir -p "$d/src"; printf '%s\n' "$DB_TS" > "$d/src/db.ts"; echo "$d"
}
# dcfg <projects-json> <exclude-json> <handlers-json> <notifiers-json>  -> the policy config text
dcfg() {
  local pj='["tsconfig.json"]' ex='[{"glob":"**/*.test.ts","reason":"tests"},{"glob":"**/*.d.ts","reason":"declarations"}]' hd='[]' nt='[]'
  [ $# -lt 1 ] || pj="$1"; [ $# -lt 2 ] || ex="$2"; [ $# -lt 3 ] || hd="$3"; [ $# -lt 4 ] || nt="$4"
  printf '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"dberrors":{"mode":"enforce","projects":%s,"paths":["src/**"],"exclude":%s,"handlers":%s,"notifiers":%s}}}' "$pj" "$ex" "$hd" "$nt"
}
# P <nn>  (statements on stdin; the first one is line 3 of src/pNN.ts)
P() { { echo "import { supabase, use, toast, onFail, unwrap, setLoading, log } from './db';"; echo "export async function fn$1() {"; cat; echo "}"; } > "$d/src/p$1.ts"; }
# run <name> <want-rc> <pattern> <repo> [policy-json]  (policy dir from a config; old-cases dir if $OLD is set)
run() {
  local name="$1" want="$2" pat="$3" repo="$4" cj="${5:-$(dcfg)}" p; p=$(mkpol "d$RANDOM$RANDOM" "$cj")
  [ -z "${OLD:-}" ] || { mkdir -p "$p/platform-old-cases"; printf '%b' "$OLD" > "$p/platform-old-cases/dberrors.txt"; }
  run_expect "$name" "$want" "$pat" bash "$CHECKS/dberrors.sh" "$repo" --policy-dir "$p"
}
# found <name> <output-file> <regex>
found() { grep -qE -- "$3" "$2" && ok "$1" || { bad "$1 (no line matching /$3/)"; }; }

echo "== C6 planted mistakes: the solution-style tsconfig (F1: references, projects lists only the solution file)"
d=$(mkfx plants); printf '{"files":[],"references":[{"path":"./tsconfig.app.json"}]}\n' > "$d/tsconfig.json"
printf '{"compilerOptions":{"strict":true,"composite":true,"noEmit":false,"outDir":"dist","skipLibCheck":true,"target":"ES2022","module":"ESNext","moduleResolution":"bundler","lib":["ES2022","DOM"]},"include":["src"]}\n' > "$d/tsconfig.app.json"
P 01 <<'EOF'
  const { data } = await supabase.from('t').select();
  use(data);
EOF
P 02 <<'EOF'
  const { data, error } = await supabase.from('t').select();
  return data;
EOF
P 03 <<'EOF'
  const { data, error } = await supabase.from('t').select();
  console.error(error);
  use(data);
EOF
P 04 <<'EOF'
  await supabase.from('t').delete().eq('id', 1);
EOF
P 05 <<'EOF'
  supabase.from('t').insert({ a: 1 });
EOF
P 06 <<'EOF'
  supabase.from('t').select().then(({ data }) => use(data));
EOF
P 07 <<'EOF'
  const [a, b] = await Promise.all([supabase.from('a').select(), supabase.from('b').select()]); use(a.data, b.data);
EOF
P 08 <<'EOF'
  const res = await supabase.from('t').select();
  use(res.data);
EOF
P 09 <<'EOF'
  const { data } = await supabase.auth.getUser();
  use(data);
EOF
{ echo "import { use } from './db';"; echo "type Untyped = { from(t: string): any };"
  echo "export async function fn10(client: Untyped) {"; echo "  const { data } = await client.from('t').select();"; echo "  use(data);"; echo "}"; } > "$d/src/p10.ts"
P 11 <<'EOF'
  const { data, error } = await supabase.from('t').select();
  if (error) {}
  use(data);
EOF
{ echo "import { supabase, use } from './db';"; echo "const loadTasks = () => supabase.from('tasks').select('*');"
  echo "export async function fn12() {"; echo "  const { data } = await loadTasks();"; echo "  use(data);"; echo "}"; } > "$d/src/p12.ts"
P 13 <<'EOF'
  const { data, error } = await supabase.from('t').select();
  if (error) return null;
  return data;
EOF
P 14 <<'EOF'
  try {
    await supabase.from('t').update({ a: 1 }).eq('id', 1);
  } catch (e) { /* never runs for a database error */ }
EOF
P 15 <<'EOF'
  const { data, error } = await supabase.from('t').select();
  if (error) { console.error(error); }
  use(data);
EOF
P 16 <<'EOF'
  const { data, error } = await supabase.from('t').select();
  if (error) { console.error(error); return null; }
  return data;
EOF
P 17 <<'EOF'
  const { data } = await supabase.rpc('do_thing', { a: 1 });
  use(data);
EOF
P 18 <<'EOF'
  await supabase.storage.from('b').upload('p', new Blob(['x']));
EOF
P 19 <<'EOF'
  const { data } = await supabase.functions.invoke('f');
  use(data);
EOF
P 20 <<'EOF'
  supabase.auth.getSession().then(({ data }) => use(data));
EOF
P 21 <<'EOF'
  const res = await supabase.from('t').select();
  unwrap(res);
EOF
P 22 <<'EOF'
  await supabase.auth.signOut();
EOF
commit "$d"; PL="$d"
p=$(mkpol plants "$(dcfg)"); out=$(bash "$CHECKS/dberrors.sh" "$PL" --policy-dir "$p" 2>&1); rc=$?; printf '%s\n' "$out" > "$T/plants.out"
[ "$rc" -eq 1 ] && ok "plants: the repo goes red (exit 1)" || { bad "plants: want exit 1, got $rc"; tail -12 "$T/plants.out"; }
found "plants: typescript version and where it comes from are printed" "$T/plants.out" "typescript $TS_VER at .*node_modules/typescript"
found "plants: the supabase packages found are printed" "$T/plants.out" "@supabase/supabase-js"
for pl in "01 destructure-no-error" "02 error-unread" "03 console-only" "04 bare-await" "05 unawaited" "06 then-no-error" \
          "08 result-no-error" "09 destructure-no-error" "11 empty-branch" "13 return-only" "15 console-only" \
          "16 console-only" "17 destructure-no-error" "18 bare-await" "19 destructure-no-error" "20 then-no-error" "21 passed-unhandled" "22 bare-await"; do
  set -- $pl; found "plant $1 ($2) is found at line 3" "$T/plants.out" "src/p$1\\.ts:3: \\[$2\\]"
done
found "plant 14 (bare await in try/catch, which never runs for a database error) is found at line 4" "$T/plants.out" "src/p14\\.ts:4: \\[bare-await\\]"
found "plant 07 (Promise.all, both results read only through .data): two sites, one per element" "$T/plants.out" "src/p07\\.ts:3: \\[promise-all:result-no-error\\].*from\\('a'\\).*"
found "plant 07 second element" "$T/plants.out" "src/p07\\.ts:3: \\[promise-all:result-no-error\\].*from\\('b'\\)"
found "plant 10 (untyped client) is judged by name and found" "$T/plants.out" "src/p10\\.ts:4: \\[destructure-no-error\\]"
found "plant 12 (wrapper, F3): the await of a repo function that returns a supabase result is judged" "$T/plants.out" "src/p12\\.ts:4: \\[destructure-no-error\\]"
! grep -qE "src/p12\.ts:2:" "$T/plants.out" && ok "plant 12: the wrapper definition itself (returned) is not a violation" || bad "plant 12: the returned builder was flagged"
found "the count of sites judged by name is printed (F4/S9: 'N sites judged by name')" "$T/plants.out" "1 sites judged by name"
found "plants: the solution tsconfig finds the sites (F1: not 0), 24 in all" "$T/plants.out" "sites: 24"
found "the failure prints a copyable key" "$T/plants.out" "key \\(copy into platform-old-cases/dberrors\\.txt\\): fn01: from\\('t'\\)\\.select: destructure-no-error"
found "the key has the table literal and the form" "$T/plants.out" "key .*: fn04: from\\('t'\\)\\.delete\\.eq: bare-await"
found "the limits are printed on every run, including the global-handler one (F5)" "$T/plants.out" "a thrown error is only visible if the app has a global handler"
found "the limits name the error-read-to-skip case" "$T/plants.out" "if \\(!err\\)"
found "the limits say a logger that only logs is a false green" "$T/plants.out" "logger.*only logs"
found "the limits name Deno edge functions with URL imports (F7)" "$T/plants.out" "Deno"
found "scope is printed with the excludes and their globs" "$T/plants.out" "scope: paths=.*exclude="
found "the limits state the handled rule for an if (error) branch (T23 fix 2)" "$T/plants.out" "calls something with error .*as an argument.*notifiers"
found "the limits say what Promise.allSettled really does (every element flagged other)" "$T/plants.out" "allSettled.*other"

echo "== C6 clean cases: one repo, exact site count"
d=$(mkfx clean)
cat > "$d/src/c01.ts" <<'EOF'
import { supabase, use } from './db';
export async function c01() {
  const { data, error } = await supabase.from('t').select();
  if (error) throw error;
  use(data);
}
export async function c01b() {
  const { data, error } = await supabase.from('t').select();
  if (error) { console.error(error); throw error; }
  return { data, error };
}
EOF
cat > "$d/src/c02.ts" <<'EOF'
import { supabase } from './db';
export async function c02() {
  const { data } = await supabase.from('t').select().throwOnError();
  return data;
}
EOF
cat > "$d/src/c03.ts" <<'EOF'
import { supabase } from './db';
export const c03 = () => supabase.from('t').select();
export async function c03b() { return supabase.from('t').select(); }
EOF
cat > "$d/src/c04.ts" <<'EOF'
import { supabase, use } from './db';
export async function c04() {
  const res = await supabase.from('t').select();
  if (res.error) throw res.error;
  use(res.data);
  const res2 = await supabase.from('u').select();
  const { error } = res2;
  if (error) throw error;
}
EOF
cat > "$d/src/c05.ts" <<'EOF'
import { supabase } from './db';
export async function c05() {
  const [a, b] = await Promise.all([supabase.from('a').select(), supabase.from('b').select()]);
  if (a.error) throw a.error;
  if (b.error) throw b.error;
}
EOF
cat > "$d/src/c06.ts" <<'EOF'
import { use } from './db';
import { fake } from './fakedb';
export async function c06() {
  use(Array.from([1, 2]), Object.fromEntries([['a', 1]]), new Map([[1, 2]]));
  await fake.from('t').select();
  const { data } = await fake.from('t').select();
  use(data);
}
EOF
cat > "$d/src/fakedb.ts" <<'EOF'
export const fake = { from(_t: string) { return { select() { return Promise.resolve({ data: [] as number[], error: null as Error | null }); } }; } };
EOF
cat > "$d/src/c07.ts" <<'EOF'
import { supabase, use } from './db';
export async function c07() {
  let q = supabase.from('t').select();
  q = q.eq('id', 1);
  const { data, error } = await q;
  if (error) throw error;
  use(data);
}
EOF
cat > "$d/src/c08.ts" <<'EOF'
import { supabase, toast, onFail } from './db';
export async function c08() {
  const { error } = await supabase.from('t').delete().eq('id', 1);
  if (error) { onFail(error); }
  const r = await supabase.from('t').delete().eq('id', 2);
  if (r.error) { toast(r.error.message); return; }
}
EOF
cat > "$d/src/c09.ts" <<'EOF'
import { supabase, use } from './db';
const loadT = () => supabase.from('t').select('*');
export async function c09() {
  const { data, error } = await loadT();
  if (error) throw error;
  use(data);
}
EOF
cat > "$d/src/c10.ts" <<'EOF'
import { supabase, use } from './db';
export function c10() {
  supabase.from('t').select().then(({ data, error }) => { if (error) throw error; use(data); });
}
EOF
cat > "$d/src/c11.ts" <<'EOF'
import { supabase, use } from './db';
export async function c11() {
  const { error: upErr } = await supabase.storage.from('b').upload('p', new Blob(['x']));
  if (!upErr) { use(1); }
  const { data } = supabase.storage.from('b').getPublicUrl('p');
  use(data);
}
EOF
cat > "$d/src/c13.ts" <<'EOF'
import { supabase, use } from './db';
export async function c13() {
  const { data, error } = await supabase.auth.getSession();
  if (error) throw error;
  const r = await supabase.rpc('x');
  if (r.error) throw r.error;
  use(data);
}
EOF
cat > "$d/src/c14.test.ts" <<'EOF'
import { supabase } from './db';
export async function c14() { await supabase.from('t').delete(); }
EOF
cat > "$d/src/types.d.ts" <<'EOF'
export type Row = { id: number };
EOF
commit "$d"; CL="$d"
run "clean: every clean case passes (exit 0), with exactly 18 sites judged" 0 "PASS.*sites: 18" "$d"
run "clean: the excluded test file is not judged (the exclude and its reason are in the scope line)" 0 "exclude=.*\\*\\*/\\*\\.test\\.ts" "$d"

echo "== C6 fix round 1: shorthand reads, the handled rule of an if (error) branch, surviving mutants"
d=$(mkfx fix1)
HEAD3="  const { data, error } = await supabase.from('t').select();"
Q() { { echo "$HEAD3"; cat; } | P "$1"; }   # Q <nn> (the lines after the destructure on stdin)
# unhandled: the branch does not throw, return the error, or pass it on
Q 01 <<'EOF'
  if (error) setLoading(false);
  use(data);
EOF
Q 02 <<'EOF'
  if (error) { setLoading(false); return }
  use(data);
EOF
Q 03 <<'EOF'
  if (error) { toast('x') }
  use(data);
EOF
Q 04 <<'EOF'
  if (error) return toast('failed');
  use(data);
EOF
Q 05 <<'EOF'
  if (!error) { use(data) } else { setLoading(false) }
EOF
P 06 <<'EOF'
  const [a, b] = await Promise.all([supabase.from('a').select(), supabase.from('b').select()]);
  if (a.error) throw a.error;
  use(a.data, b.data);
EOF
P 07 <<'EOF'
  use(await supabase.from('t').select());
EOF
P 08 <<'EOF'
  await Promise.allSettled([supabase.from('t').select()]);
EOF
Q 09 <<'EOF'
  if (error) { console.error(error); setLoading(false); }
  use(data);
EOF
Q 10 <<'EOF'
  if (!error) { throw new Error('unexpected') } else { setLoading(false) }
EOF
# handled: the error travels, is thrown, or is an argument
Q 20 <<'EOF'
  return { data, error };
EOF
Q 21 <<'EOF'
  const out = { error };
  throw out;
EOF
Q 22 <<'EOF'
  if (error) return { error };
  use(data);
EOF
Q 23 <<'EOF'
  if (error) toast(error.message);
  use(data);
EOF
Q 24 <<'EOF'
  if (error) { setLoading(false); log.error(error); }
  use(data);
EOF
Q 25 <<'EOF'
  if (error) { setLoading(false); throw new Error('x'); }
  use(data);
EOF
Q 26 <<'EOF'
  if (!error) { use(data) } else { throw error }
EOF
Q 27 <<'EOF'
  if (error) { setLoading(false); return toast(error.message); }
  use(data);
EOF
Q 29 <<'EOF'
  if (!error) { use(data) } else { throw new Error('x') }
EOF
commit "$d"
p=$(mkpol fix1 "$(dcfg)"); bash "$CHECKS/dberrors.sh" "$d" --policy-dir "$p" > "$T/fix1.out" 2>&1; rc=$?
[ "$rc" -eq 1 ] && ok "fix1: exit 1" || { bad "fix1: want 1, got $rc"; tail -12 "$T/fix1.out"; }
found "if (error) setLoading(false): not handled" "$T/fix1.out" "src/p01\\.ts:3: \\[no-handling\\]"
found "if (error) { setLoading(false); return }: not handled" "$T/fix1.out" "src/p02\\.ts:3: \\[return-only\\]"
found "if (error) { toast('x') } without notifiers: not handled" "$T/fix1.out" "src/p03\\.ts:3: \\[no-handling\\]"
found "if (error) return toast('failed') is judged as toast(); return: not handled" "$T/fix1.out" "src/p04\\.ts:3: \\[return-only\\]"
found "if (!error) {..} else { setLoading(false) }: the else branch is judged (M5)" "$T/fix1.out" "src/p05\\.ts:3: \\[no-handling\\]"
found "if (!error) { throw } else { setLoading(false) }: the error branch is the else, not handled (M5)" "$T/fix1.out" "src/p10\\.ts:3: \\[no-handling\\]"
found "Promise.all: the unhandled second element is flagged (M6)" "$T/fix1.out" "src/p06\\.ts:3: \\[promise-all:result-no-error\\] fn06: from\\('b'\\)"
! grep -qE "fn06: from\\('a'\\)" "$T/fix1.out" && ok "Promise.all: the handled first element is not flagged" || bad "fix1: p06 element a was flagged"
found "a result passed straight to a function is passed-unhandled (M13)" "$T/fix1.out" "src/p07\\.ts:3: \\[passed-unhandled\\]"
found "Promise.allSettled: every element is flagged other" "$T/fix1.out" "src/p08\\.ts:3: \\[other\\]"
found "console plus a call that ignores error: not handled" "$T/fix1.out" "src/p09\\.ts:3: \\[no-handling\\]"
for n in 20 21 22 23 24 25 26 27 29; do ! grep -qE "src/p$n\\.ts" "$T/fix1.out" && ok "fix1 p$n is handled" || bad "fix1 p$n was flagged"; done
found "fix1: 20 sites judged" "$T/fix1.out" "sites: 20 judged"
found "fix1: 10 not handled" "$T/fix1.out" "handled: 10; not handled: 10;"

echo "== C6 notifiers (a call name that tells the user, listed with a reason)"
d=$(mkfx notif)
Q 01 <<'EOF'
  if (error) { toast('failed'); }
  use(data);
EOF
Q 02 <<'EOF'
  if (error) return toast('failed');
  use(data);
EOF
commit "$d"
NT='[{"name":"toast","reason":"shows a message to the user"}]'
run "notifier not listed: toast('x') in the branch is not handled -> 1" 1 "src/p01\\.ts:3: \\[no-handling\\]" "$d"
run "notifier listed: toast() and return toast() are handled -> 0" 0 "PASS" "$d" "$(dcfg '["tsconfig.json"]' '[]' '[]' "$NT")"
run "the notifier and its reason are printed in the run" 0 "notifier: toast \\(shows a message to the user\\)" "$d" "$(dcfg '["tsconfig.json"]' '[]' '[]' "$NT")"

echo "== C6 fix round 2: a read of error inside the error branch is handling only in one of the four forms (R2-1)"
d=$(mkfx fix2)
Q 01 <<'EOF'
  if (error) { const m = error; }
  use(data);
EOF
Q 02 <<'EOF'
  let last: unknown;
  if (error) { last = error; setLoading(false) }
  use(data, last);
EOF
Q 03 <<'EOF'
  if (error) { error.message; return }
  use(data);
EOF
P 04 <<'EOF'
  const res = await supabase.from('t').delete();
  if (res.error) { const m = res.error; }
EOF
Q 05 <<'EOF'
  let last: unknown;
  if (!error) { use(data) } else { last = error }
  use(last);
EOF
# still handled: the four forms inside the branch, and reads outside any branch
Q 20 <<'EOF'
  if (error) { setLoading(false); use(error.message); }
EOF
Q 21 <<'EOF'
  if (error) { const m = error; throw m; }
EOF
Q 22 <<'EOF'
  if (error) { if (error.code === 'x') { throw error } else { use(1) } }
  use(data);
EOF
Q 23 <<'EOF'
  setLoading(!!error);
  use(data);
EOF
Q 24 <<'EOF'
  if (error) setLoading(false);
  use({ failed: !!error });
EOF
P 25 <<'EOF'
  const res = await supabase.from('t').delete();
  if (res.error) { use(res.error.message); }
EOF
Q 26 <<'EOF'
  if (error) { setTimeout(() => toast(error.message)); }
EOF
commit "$d"
p=$(mkpol fix2 "$(dcfg)"); bash "$CHECKS/dberrors.sh" "$d" --policy-dir "$p" > "$T/fix2.out" 2>&1; rc=$?
[ "$rc" -eq 1 ] && ok "fix2: exit 1" || { bad "fix2: want 1, got $rc"; tail -12 "$T/fix2.out"; }
found "if (error) { const m = error }: not handled" "$T/fix2.out" "src/p01\\.ts:3: \\[no-handling\\]"
found "if (error) { last = error; setLoading(false) }: not handled" "$T/fix2.out" "src/p02\\.ts:3: \\[no-handling\\]"
found "if (error) { error.message; return }: not handled" "$T/fix2.out" "src/p03\\.ts:3: \\[(no-handling|return-only)\\]"
found "if (res.error) { const m = res.error }: not handled" "$T/fix2.out" "src/p04\\.ts:3: \\[no-handling\\]"
found "if (!error) {..} else { last = error }: the else is the error branch, not handled" "$T/fix2.out" "src/p05\\.ts:3: \\[no-handling\\]"
for n in 20 21 22 23 24 25 26; do ! grep -qE "src/p$n\\.ts" "$T/fix2.out" && ok "fix2 p$n is handled" || bad "fix2 p$n was flagged"; done
found "fix2: 12 sites judged" "$T/fix2.out" "sites: 12 judged"
found "fix2: 5 not handled" "$T/fix2.out" "handled: 7; not handled: 5;"
found "the limits say a read of error outside an if (error) branch counts as handled" "$T/fix2.out" "outside an .if \\(error\\). branch.*counts as handled"

echo "== C6 configured handlers"
d=$(mkfx handlers); P 01 <<'EOF'
  const res = await supabase.from('t').select();
  unwrap(res);
EOF
commit "$d"
run "a handler that is not configured: passing the result to unwrap() is not handled -> 1" 1 "passed-unhandled" "$d"
run "a configured handler: unwrap(res) is handled -> 0" 0 "PASS" "$d" "$(dcfg '["tsconfig.json"]' '[]' '["unwrap"]')"

echo "== C6 markers (F9: the statement's first line)"
d=$(mkfx markers)
cat > "$d/src/m1.ts" <<'EOF'
import { supabase } from './db';
export async function m1() {
  // db-error-ok: fire-and-forget log write, losing it is fine
  await supabase.from('log').insert({ a: 1 });
  await supabase.from('log').insert({ a: 2 }); // db-error-ok: same, trailing
  const [a, b] = await Promise.all([ // db-error-ok: both are read below by the caller
    supabase.from('a').select(),
    supabase.from('b').select(),
  ]);
  return [a, b];
}
EOF
commit "$d"
run "marker above the statement, trailing marker, and a marker on the first line of a multi-line statement -> 0" 0 "PASS" "$d"
d=$(mkfx markers2)
cat > "$d/src/m2.ts" <<'EOF'
import { supabase } from './db';
export async function m2() {
  // db-error-ok:
  await supabase.from('log').insert({ a: 1 });
}
EOF
commit "$d"
run "marker without a reason -> 1 and says so" 1 "without a reason" "$d"
d=$(mkfx markers3)
cat > "$d/src/m3.ts" <<'EOF'
import { supabase } from './db';
export async function m3() {
  // db-error-ok: this is for the next statement only
  await supabase.from('log').insert({ a: 1 });
  await supabase.from('log').insert({ a: 2 });
  const s = "// db-error-ok: inside a string does not count";
  await supabase.from('log').insert({ a: s });
  const [a, b] = await Promise.all([
    // db-error-ok: a marker inside the statement, not on its first line
    supabase.from('a').select(),
    supabase.from('b').select(),
  ]);
  return [a, b];
}
EOF
commit "$d"; p=$(mkpol mk3 "$(dcfg)"); bash "$CHECKS/dberrors.sh" "$d" --policy-dir "$p" > "$T/mk3.out" 2>&1; rc=$?
[ "$rc" -eq 1 ] && ok "a marker covers one statement only; strings and inner lines do not count -> 1" || { bad "markers3 want 1 got $rc"; tail "$T/mk3.out"; }
found "second statement is still flagged" "$T/mk3.out" "src/m3\\.ts:5: "
found "marker in a string does not allow (same key as line 5, so it is listed as 'also at line')" "$T/mk3.out" "src/m3\\.ts:5: .*also at line 7"
found "marker inside a multi-line statement, not on its first line, does not allow" "$T/mk3.out" "src/m3\\.ts:10: "
found "every marker used is listed in the run output" "$T/mk3.out" "db-error-ok: this is for the next statement only"

echo "== C6 old cases (C2/C7 format: file<TAB>count<TAB>reason<TAB>key)"
d=$(mkfx old)
cat > "$d/src/o.ts" <<'EOF'
import { supabase } from './db';
export async function oldFn() {
  await supabase.from('t').delete().eq('id', 1);
  await supabase.from('t').delete().eq('id', 2);
}
EOF
commit "$d"; OD="$d"
KEY="oldFn: from('t').delete.eq: bare-await"
OLD="src/o.ts\t2\tlegacy, fixed in T24\t$KEY\n" run "old case with the right count -> 0" 0 "PASS" "$d"
OLD="src/o.ts\t1\tlegacy\t$KEY\n" run "count lower than present: one is new -> 1, says '1 more than the 1 listed'" 1 "1 more than the 1 listed" "$d"
OLD="src/o.ts\t3\tlegacy\t$KEY\n" run "count higher than present: stale -> 0 with a note to shrink it" 0 "old case listed 3, present 2" "$d"
OLD="src/o.ts\t2\tlegacy\toldFn: from('gone').delete: bare-await\n" run "a key that is no longer present: the sites are new -> 1, and the stale entry is noted" 1 "listed 2, present 0" "$d"
OLD="src/o.ts\t2\t\t$KEY\n" run "old case without a reason -> 1" 1 "without a reason" "$d"
OLD="src/o.ts 2 no tabs\n" run "malformed old-case line -> 2" 2 "want 'file<TAB>count<TAB>reason<TAB>text'" "$d"
OLD="# a comment\n\nsrc/o.ts\t2\tlegacy\t  oldFn:   from('t').delete.eq:  bare-await  \n" run "comments, blank lines and extra whitespace in the key are fine -> 0" 0 "PASS" "$d"
# the key printed by a failure can be pasted as it is
p=$(mkpol oldkey "$(dcfg)"); bash "$CHECKS/dberrors.sh" "$d" --policy-dir "$p" > "$T/oldkey.out" 2>&1
k=$(grep -m1 'key (copy into platform-old-cases/dberrors.txt):' "$T/oldkey.out" | sed 's/^.*dberrors.txt): //')
[ "$k" = "$KEY" ] && ok "the printed key is the full key" || bad "printed key '$k' differs from '$KEY'"
OLD="src/o.ts\t2\tfrom the failure message\t$k\n" run "the printed key, pasted into the file with the count, passes (round trip)" 0 "PASS" "$d"
# old cases come from the policy dir, never from the branch
mkdir -p "$d/platform-old-cases"; printf 'src/o.ts\t2\tbranch adds its own\t%s\n' "$KEY" > "$d/platform-old-cases/dberrors.txt"; commit "$d" "branch old case"
unset OLD; run "an old-cases file on the branch is not read (policy dir has none) -> 1" 1 "bare-await" "$d"

echo "== C6 exit 2: could not check, never '0 drops'"
d=$(mkfx nosb tpl-ts); printf "export const a: number = 1;\n" > "$d/src/a.ts"; commit "$d"
run "no @supabase types installed -> 2, never a green 0" 2 "no @supabase" "$d"
d=$(mkfx nosites); printf "export const a: number = 1;\n" > "$d/src/a.ts"; commit "$d"
run "supabase installed but no database call in the configured paths -> 2" 2 "0 sites" "$d"
d=$(mkfx notscov); P 01 <<'EOF'
  await supabase.from('t').delete();
EOF
mkdir -p "$d/other"; printf "import { supabase } from '../src/db';\nexport async function z() { await supabase.from('t').delete(); }\n" > "$d/other/z.ts"; commit "$d"
run "a file in paths that no program contains -> 2" 2 "in no program|not in any" "$d" "$(printf '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"dberrors":{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**","other/**"],"exclude":[],"handlers":[]}}}')"
d=$(mkfx nots tpl-sb); printf "export const a: number = 1;\n" > "$d/src/a.ts"; commit "$d"
run "typescript not installed by the lockfile -> 2" 2 "typescript is not installed" "$d"
d=$(mkfx badproj); P 01 <<'EOF'
  await supabase.from('t').delete();
EOF
commit "$d"
run "a configured project that does not exist -> 2" 2 "does not exist|not parseable" "$d" "$(dcfg '["nope.json"]')"
printf '{ "compilerOptions": ' > "$d/tsconfig.json"; commit "$d" broken
run "a project that cannot be parsed -> 2" 2 "not parseable|COULD NOT CHECK" "$d"
d=$(mkfx nolock); P 01 <<'EOF'
  await supabase.from('t').delete();
EOF
rm "$d/bun.lock"; commit "$d"
run "no bun.lock -> 2" 2 "bun.lock" "$d"
d=$(mkfx oldlock); P 01 <<'EOF'
  await supabase.from('t').delete();
EOF
printf '{"name":"fx","private":true,"devDependencies":{"typescript":"5.6.2","@supabase/supabase-js":"%s"}}\n' "$SB_VER" > "$d/package.json"; commit "$d"
run "lockfile out of date -> 1 with the fix message" 1 "lockfile out of date" "$d"
d=$(mkfx tracked); P 01 <<'EOF'
  await supabase.from('t').delete();
EOF
mkdir -p "$d/sub/node_modules/x"; echo x > "$d/sub/node_modules/x/i.js"; git -C "$d" add -A -f; git -C "$d" commit -q -m nm
run "tracked node_modules -> 1" 1 "tracked node_modules" "$d"

echo "== C6 off, must-run, own job"
d=$(mkfx off); commit "$d"
OFFC='{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"dberrors":{"mode":"off","reason":"not piloted yet"}}}'
run "mode off -> SKIPPED, 0" 0 "SKIPPED" "$d" "$OFFC"
p=$(mkpol offm "$OFFC"); run_expect "mode off with --must-run -> 2" 2 "must|expected|off" bash "$CHECKS/dberrors.sh" "$d" --policy-dir "$p" --must-run
run "dberrors absent from the config = off, 'not configured', 0" 0 "not configured" "$d" "$CFG_ALL"

echo "== validate-config.py: checks.dberrors"
VC() { python3 -I "$CHECKS/validate-config.py" "$@"; }
vc() {  # vc <name> <want-rc> <pattern> <dberrors-json>
  local p; p=$(mkpol "v$RANDOM" "{\"version\":1,\"checks\":{\"secrets\":{\"mode\":\"enforce\"},\"destructive\":{\"mode\":\"enforce\"},\"build\":{\"mode\":\"off\",\"reason\":\"x\"},\"dberrors\":$4}}")
  run_expect "$1" "$2" "$3" python3 -I "$CHECKS/validate-config.py" "$p"
}
vc "enforce with projects and paths -> 0" 0 "run.dberrors=true" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**"]}'
vc "enforce without projects -> 2" 2 "projects" '{"mode":"enforce","paths":["src/**"]}'
vc "enforce without paths -> 2" 2 "paths" '{"mode":"enforce","projects":["tsconfig.json"]}'
vc "paths as a file pattern -> 2 (directory globs, as C7)" 2 "directory globs" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**/*.ts"]}'
vc "exclude without a reason -> 2" 2 "reason" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**"],"exclude":[{"glob":"x/**"}]}'
vc "exclude with a reason -> 0" 0 "run.dberrors=true" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**"],"exclude":[{"glob":"x/**","reason":"tests"}]}'
vc "handlers must be non-empty strings -> 2" 2 "handlers" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**"],"handlers":[1]}'
vc "notifiers with a reason -> 0" 0 "run.dberrors=true" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**"],"notifiers":[{"name":"toast","reason":"shows a message"}]}'
vc "a notifier without a reason -> 2" 2 "reason" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**"],"notifiers":[{"name":"toast"}]}'
vc "a notifier that is a plain string -> 2" 2 "notifiers" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**"],"notifiers":["toast"]}'
vc "unknown key -> 2" 2 "unknown key" '{"mode":"enforce","projects":["tsconfig.json"],"paths":["src/**"],"mode2":1}'
vc "mode off without a reason -> 2" 2 "reason" '{"mode":"off"}'
vc "mode off with a reason -> 0, run.dberrors=false" 0 "run.dberrors=false" '{"mode":"off","reason":"later"}'
vc "projects must be a list of non-empty strings -> 2" 2 "projects" '{"mode":"enforce","projects":[""],"paths":["src/**"]}'
p=$(mkpol vabs "$CFG_ALL"); out=$(VC "$p"); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "run.dberrors=false" && printf '%s' "$out" | grep -q 'not configured' && ok "absent checks.dberrors -> off, 'not configured' (a required key would deadlock the pin bump)" || bad "absent dberrors (rc=$rc)"
out=$(VC "$p" --github-output); [ "$(printf '%s\n' "$out" | tail -3 | head -1)" = "run_dberrors=false" ] && ok "--github-output has run_dberrors before run_rules" || bad "--github-output: $out"
out=$(VC "$(mkpol vblk "$(dcfg)")" --block); printf '%s' "$out" | grep -qi "database errors" && ok "--block names C6 when it is on" || { bad "--block"; echo "$out"; }

echo "== C6 checks.dberrors.root: the package in a subfolder, bun.lock or package-lock.json"
NODEBIN="$(bash "$CHECKS/fetch-tool.sh" node "$T/tools")" || { echo "cannot fetch the pinned node"; exit 2; }
mkdir -p "$T/tpl-npm"; cp "$T/tpl/package.json" "$T/tpl-npm/"
( cd "$T/tpl-npm" && env -i PATH="$(dirname "$NODEBIN"):/usr/bin:/bin" HOME="$T/bunhome" "$NODEBIN" "$(dirname "$NODEBIN")/../lib/node_modules/npm/bin/npm-cli.js" install --package-lock-only --ignore-scripts >/dev/null 2>&1 ) || { echo "cannot create the package-lock fixture"; exit 2; }
# mksub <name> <template> <lockfile> -> repo $R with the package in web/; $d is web/ so that P plants there
mksub() { R=$(mkrepo "$1"); printf 'node_modules\n' > "$R/.gitignore"; d="$R/web"; mkdir -p "$d/src"
  cp "$T/$2/package.json" "$T/$2/$3" "$d/"; printf '%s\n' "$TSC_PLAIN" > "$d/tsconfig.json"; printf '%s\n' "$DB_TS" > "$d/src/db.ts"; }
# rcfg <root>
rcfg() { printf '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"dberrors":{"mode":"enforce","root":"%s","projects":["web/tsconfig.json"],"paths":["web/src/**"]}}}' "$1"; }
PLANT="  await supabase.from('t').delete();"
CLEAN="  const { error } = await supabase.from('t').delete(); if (error) throw error;"
for k in "bun tpl bun.lock" "npm tpl-npm package-lock.json"; do
  read -r n tpl lock <<<"$k"
  mksub "sub-$n" "$tpl" "$lock"; echo "$PLANT" | P 01; commit "$R"
  run "root with $lock: the planted mistake is found, path repo-relative" 1 "web/src/p01.ts:3: \[bare-await\]" "$R" "$(rcfg web)"
  mksub "ok-$n" "$tpl" "$lock"; echo "$CLEAN" | P 01; commit "$R"
  run "root with $lock: a clean repo passes" 0 "PASS: .*sites: 1 " "$R" "$(rcfg web)"
done
mksub stale tpl-npm package-lock.json; echo "$CLEAN" | P 01
printf '{"name":"fx","private":true,"devDependencies":{"typescript":"5.6.2","@supabase/supabase-js":"%s"}}\n' "$SB_VER" > "$d/package.json"; commit "$R"
run "package-lock.json out of date -> 1" 1 "lockfile out of date" "$R" "$(rcfg web)"
mksub both tpl bun.lock; cp "$T/tpl-npm/package-lock.json" "$d/"; echo "$CLEAN" | P 01; commit "$R"
run "both lockfiles in a root -> 2" 2 "both bun.lock and package-lock.json" "$R" "$(rcfg web)"
mksub bare tpl bun.lock; rm "$d/bun.lock"; echo "$CLEAN" | P 01; commit "$R"
run "no lockfile in root -> 2" 2 "no bun.lock or package-lock.json" "$R" "$(rcfg web)"
run "root that does not exist -> 2" 2 "not a folder of this repo" "$R" "$(rcfg nope)"
mksub linked tpl bun.lock; echo "$CLEAN" | P 01; ln -s web "$R/alias"; mkdir -p "$T/outside"; ln -s "$T/outside" "$R/out"; commit "$R"
run "root that is a link -> 2" 2 "not a folder of this repo" "$R" "$(rcfg alias)"
run "root that links outside the repo -> 2" 2 "not a folder of this repo" "$R" "$(rcfg out)"
mksub wrap tpl-npm package-lock.json; mv "$d/package-lock.json" "$d/npm-shrinkwrap.json"; echo "$CLEAN" | P 01; commit "$R"
run "npm-shrinkwrap.json on its own -> 2" 2 "npm-shrinkwrap.json in web" "$R" "$(rcfg web)"
for k in "npm tpl-npm package-lock.json" "bun tpl bun.lock"; do
  read -r n tpl lock <<<"$k"
  mksub "wrap-$n" "$tpl" "$lock"; cp "$T/tpl-npm/package-lock.json" "$d/npm-shrinkwrap.json"; echo "$CLEAN" | P 01; commit "$R"
  run "npm-shrinkwrap.json beside $lock -> 2" 2 "npm-shrinkwrap.json in web" "$R" "$(rcfg web)"
done
# a PR may not run its own code during the install: an install script, or its own "git" named in its .npmrc
# (npm calls git for a git dependency). --ignore-scripts stops the first, --git=/usr/bin/git the second.
GD=$(mkrepo gitdep); printf '{"name":"gitdep","version":"1.0.0"}\n' > "$GD/package.json"; commit "$GD"
mksub hostile tpl-npm package-lock.json; echo "$CLEAN" | P 01
printf '{"name":"fx","private":true,"scripts":{"preinstall":"echo script >> %s"},"devDependencies":{"typescript":"%s","@supabase/supabase-js":"%s","gitdep":"git+file://%s"}}\n' "$T/pr-ran" "$TS_VER" "$SB_VER" "$GD" > "$d/package.json"
( cd "$d" && env -i PATH="$(dirname "$NODEBIN"):/usr/bin:/bin" HOME="$T/bunhome" "$NODEBIN" "$(dirname "$NODEBIN")/../lib/node_modules/npm/bin/npm-cli.js" install --package-lock-only --ignore-scripts >/dev/null 2>&1 ) || { echo "cannot create the git-dependency lockfile"; exit 2; }
printf '#!/bin/sh\necho git >> %s\nexec /usr/bin/git "$@"\n' "$T/pr-ran" > "$d/own-git"; chmod +x "$d/own-git"
printf 'git=%s\n' "$d/own-git" > "$d/.npmrc"; commit "$R"
run "a PR with its own .npmrc and a git dependency installs and passes" 0 "PASS" "$R" "$(rcfg web)"
[ ! -e "$T/pr-ran" ] && ok "the install ran none of the PR's code" || bad "the install ran the PR's code: $(sort -u "$T/pr-ran" | tr '\n' ' ')"
for bad_root in .. /tmp web/ -x web/../..; do
  vc "root '$bad_root' -> 2" 2 "root must be" "{\"mode\":\"enforce\",\"root\":\"$bad_root\",\"projects\":[\"tsconfig.json\"],\"paths\":[\"src/**\"]}"
done

summary "test-dberrors"
