#!/usr/bin/env bash
# Self-tests for C3 database access (checks/access.sh, access.py, access-standin.sql) and its config in
# validate-config.py. The real check runs on fixture repos in a temp dir against the pinned Postgres build, so this
# test needs the network once (the build is fetched and sha256-checked like every other tool). Rule 1-9: one red case
# each, and the near-misses that must stay green.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"
source "$HERE/lib/testlib.sh"
export CHECKS_TOOLS_DIR="$T/tools"   # one download per test run
export TMPDIR="$T"                   # short socket paths: mktemp -d honours TMPDIR

PG="$(bash "$CHECKS/fetch-tool.sh" postgres "$T/tools")" || { echo "cannot fetch the pinned postgres"; exit 2; }
[ -x "$PG" ] && "$(dirname "$PG")/postgres" --version | grep -q ' 15\.' && ok "the pinned build is Postgres 15 (live's major version)" || bad "pinned postgres is not 15"

# mig <repo> <file-name> (SQL on stdin)
mig() { mkdir -p "$1/supabase/migrations"; cat > "$1/supabase/migrations/$2"; }
# pol <name> <access-json> -> a policy dir
pol() { mkpol "$1" "{\"version\":1,\"checks\":{\"secrets\":{\"mode\":\"off\",\"reason\":\"x\"},\"destructive\":{\"mode\":\"off\",\"reason\":\"x\"},\"build\":{\"mode\":\"off\",\"reason\":\"x\"},\"access\":$2}}"; }
# acc <name> <want-rc> <pattern> <repo> <policy-dir> [more args]
acc() { local name="$1" want="$2" pat="$3" repo="$4" pd="$5"; shift 5; run_expect "$name" "$want" "$pat" bash "$CHECKS/access.sh" "$repo" --policy-dir "$pd" "$@"; }
# run once, keep the output for several line checks
runout() { OUT="$T/out-$1.txt"; bash "$CHECKS/access.sh" "$2" --policy-dir "$3" >"$OUT" 2>&1; RC=$?; }
has() { grep -qE -- "$3" "$2" && ok "$1" || { bad "$1 (no line matching /$3/)"; grep -E 'FINDING|rule|COULD' "$2" | head -5 | sed 's/^/       /'; }; }
hasnt() { grep -qE -- "$3" "$2" && { bad "$1 (a line matches /$3/)"; grep -E -- "$3" "$2" | head -3 | sed 's/^/       /'; } || ok "$1"; }

GOOD='{"mode":"enforce","schemas":["public"]}'

echo "== a clean repo with every near-miss: green"
d=$(mkrepo clean)
mig "$d" 20260101000000_base.sql <<'EOF'
-- a first migration that opens things up; the second one closes them: the END STATE is judged, not the text
create table public.items (id uuid primary key default gen_random_uuid(), owner uuid references auth.users (id), name text);
alter table public.items enable row level security;
create policy early_open on public.items for select using (true);
grant select on public.items to anon;
create function public.early() returns int language sql as $$ select 1 $$;
EOF
mig "$d" 20260102000000_close.sql <<'EOF'
drop policy early_open on public.items;
revoke all on public.items from anon;
drop function public.early();
-- an RLS table with a policy for authenticated: write grants are covered by the FOR ALL policy; RLS is on but not forced
grant select, insert, update, delete on public.items to authenticated;
create policy items_all on public.items for all to authenticated using (owner = auth.uid()) with check (owner = auth.uid());
-- a second table: a read policy and no write grant; a policy listing two roles; a non-trivial using expression
create table public.notes (id int primary key, owner uuid);
alter table public.notes enable row level security;
revoke all on public.notes from anon;
revoke insert, update, delete on public.notes from authenticated;
create policy notes_read on public.notes for select to authenticated, service_role using (auth.uid() is not null);
-- a trigger function keeps PUBLIC EXECUTE: not callable through the API, exempt
create function public.touch() returns trigger language plpgsql as $$ begin return new; end $$;
-- SECURITY DEFINER: search_path '' and a list are both accepted; execute revoked from PUBLIC and anon
create function public.me() returns uuid language sql security definer set search_path = '' stable as $$ select auth.uid() $$;
revoke execute on function public.me() from public, anon;
create function public.me2() returns uuid language sql security definer set search_path = public, pg_temp stable as $$ select auth.uid() $$;
revoke execute on function public.me2() from public, anon;
-- a trigger function that is SECURITY DEFINER: the execute part does not apply
create function public.trg_def() returns trigger language plpgsql security definer set search_path = '' as $$ begin return new; end $$;
create view public.items_v with (security_invoker = true) as select * from public.items;
revoke all on public.items_v from anon;
insert into storage.buckets (id, name, public) values ('private-files', 'private-files', false);
create policy own_files on storage.objects for select to authenticated using (bucket_id = 'private-files');
EOF
runout clean "$d" "$(pol clean "$GOOD")"
[ "$RC" -eq 0 ] && ok "clean repo: exit 0" || { bad "clean repo: exit $RC"; tail -15 "$OUT" | sed 's/^/       /'; }
has "prints what rule 1 looked at (tables per schema)" "$OUT" 'rule 1 .*looked at public 2 tables'
has "prints what rule 4 looked at (policies per schema, storage included)" "$OUT" 'rule 4 .*public 2 policies, storage 1 policies; storage 0 public bucket'
has "prints what rule 6 looked at" "$OUT" 'rule 6 .*public 3 SECURITY DEFINER functions'
has "prints what rule 7 looked at" "$OUT" 'rule 7 .*public 1 views'
has "says that apply-twice is off without a cut" "$OUT" 'apply twice: off'
has "ends with PASS" "$OUT" '^PASS: 2 migrations applied'

echo "== every rule red on a planted mistake (one repo, one file per rule; each finding is named)"
d=$(mkrepo bad)
mig "$d" 20260101000000_plants.sql <<'EOF'
-- rule 1: no RLS
create table public.t_norls (id int); revoke all on public.t_norls from anon;
-- rule 2: RLS on, no policy
create table public.t_nopol (id int); alter table public.t_nopol enable row level security; revoke all on public.t_nopol from anon;
-- rule 3: anon grants. Live's default privileges give anon SELECT on every new table and view; sequences and columns need an explicit grant;
-- a function keeps Postgres's own PUBLIC EXECUTE
create table public.t_anon (id serial primary key); alter table public.t_anon enable row level security;
grant usage on sequence public.t_anon_id_seq to anon;
create policy p_ok on public.t_anon for select to authenticated using (auth.uid() is not null);
create view public.v_anon with (security_invoker = true) as select * from public.t_anon;
create function public.f_pub(a int) returns int language sql as $$ select a $$;
create table public.t_col (a int, b int); alter table public.t_col enable row level security;
create policy p_ok on public.t_col for select to authenticated using (auth.uid() is not null);
revoke all on public.t_col from anon; grant select (a) on public.t_col to anon;
-- rule 4: policies that reach PUBLIC or anon; a policy on storage.objects; a public bucket
create table public.t_pol (id int); alter table public.t_pol enable row level security; revoke all on public.t_pol from anon;
create policy p_noto on public.t_pol for select using (id > 0);
create policy p_anon on public.t_pol for select to anon using (id > 0);
create policy p_topublic on public.t_pol for select to public using (id > 0);
create policy p_obj_open on storage.objects for select using (bucket_id = 'open-bucket');
insert into storage.buckets (id, name, public) values ('open-bucket', 'open-bucket', true);
-- rule 5: (true) in USING and in WITH CHECK, also for authenticated
create table public.t_true (id int); alter table public.t_true enable row level security; revoke all on public.t_true from anon;
create policy p_true on public.t_true for select to authenticated using (true);
create policy p_check on public.t_true for insert to authenticated with check (true);
-- rule 6: a definer function without search_path, and one that anon can execute
create function public.def_nosp() returns int language sql security definer as $$ select 1 $$;
revoke execute on function public.def_nosp() from public, anon;
create function public.def_anon() returns int language sql security definer set search_path = '' as $$ select 1 $$;
-- rule 7: a view without security_invoker
create view public.v_inv as select * from public.t_norls; revoke all on public.v_inv from anon;
-- rule 8: write grants to authenticated, a SELECT policy only
create table public.t_w (id int); alter table public.t_w enable row level security; revoke all on public.t_w from anon;
grant select, insert, update, delete on public.t_w to authenticated;
create policy p_sel on public.t_w for select to authenticated using (auth.uid() is not null);
-- near-miss for rule 8: a restrictive policy does not allow anything by itself
create table public.t_restr (id int); alter table public.t_restr enable row level security; revoke all on public.t_restr from anon;
grant insert on public.t_restr to authenticated;
create policy p_r on public.t_restr as restrictive for insert to authenticated with check (auth.uid() is not null);
EOF
runout bad "$d" "$(pol bad "$GOOD")"
[ "$RC" -eq 1 ] && ok "planted repo: exit 1" || bad "planted repo: exit $RC"
has "rule 1: a table without RLS" "$OUT" 'FINDING public\.t_norls: rule 1:'
has "rule 2: an RLS table without a policy" "$OUT" 'FINDING public\.t_nopol: rule 2:'
has "rule 3: anon grant on a table" "$OUT" 'FINDING public\.t_anon#anon:SELECT: rule 3:'
has "rule 3: anon grant on a view" "$OUT" 'FINDING public\.v_anon#anon:SELECT: rule 3:'
has "rule 3: anon grant on a sequence" "$OUT" 'FINDING public\.t_anon_id_seq#anon:USAGE: rule 3:'
has "rule 3: anon grant on one column" "$OUT" 'FINDING public\.t_col\.a#anon:SELECT: rule 3:'
has "rule 3: PUBLIC EXECUTE on a function (the Postgres default)" "$OUT" 'FINDING public\.f_pub\(a integer\)#PUBLIC:EXECUTE: rule 3:'
has "rule 4: a policy without TO" "$OUT" 'FINDING public\.t_pol#p_noto: rule 4: policy reaches PUBLIC'
has "rule 4: a policy TO anon" "$OUT" 'FINDING public\.t_pol#p_anon: rule 4: policy reaches anon'
has "rule 4: a policy TO public" "$OUT" 'FINDING public\.t_pol#p_topublic: rule 4: policy reaches PUBLIC'
has "rule 4: a policy on storage.objects without TO" "$OUT" 'FINDING storage\.objects#p_obj_open: rule 4:'
has "rule 4: a public bucket" "$OUT" 'FINDING storage\.buckets#open-bucket: rule 4: the bucket is public'
has "rule 5: USING (true) even TO authenticated" "$OUT" 'FINDING public\.t_true#p_true:USING: rule 5:'
has "rule 5: WITH CHECK (true)" "$OUT" 'FINDING public\.t_true#p_check:WITH CHECK: rule 5:'
has "rule 6: SECURITY DEFINER without search_path" "$OUT" 'FINDING public\.def_nosp\(\)#search_path: rule 6:'
has "rule 6: SECURITY DEFINER executable by anon" "$OUT" 'FINDING public\.def_anon\(\)#execute: rule 6:'
has "rule 7: a view without security_invoker" "$OUT" 'FINDING public\.v_inv: rule 7:'
has "rule 8: UPDATE grant without a policy" "$OUT" 'FINDING public\.t_w#UPDATE: rule 8:'
has "rule 8: INSERT grant without a policy" "$OUT" 'FINDING public\.t_w#INSERT: rule 8:'
has "rule 8: DELETE grant without a policy" "$OUT" 'FINDING public\.t_w#DELETE: rule 8:'
has "rule 8: a restrictive policy alone does not cover INSERT" "$OUT" 'FINDING public\.t_restr#INSERT: rule 8:'
hasnt "rule 3 near-miss: the column grant does not make a table-level finding" "$OUT" 'FINDING public\.t_col#anon'
hasnt "rule 8 near-miss: the SELECT policy is not a finding for SELECT" "$OUT" 'public\.t_w#SELECT'
hasnt "rule 1 near-miss: a table with RLS is not listed" "$OUT" 'FINDING public\.t_nopol: rule 1'

echo "== rule 9: nothing to check is red; a migration that fails is red"
d=$(mkrepo nomig); mkdir -p "$d/supabase"; echo x > "$d/supabase/README"
acc "0 migrations -> red" 1 'rule 9: no migration found' "$d" "$(pol n0 "$GOOD")"
d=$(mkrepo notab); mig "$d" 20260101000000_f.sql <<'EOF'
create function public.f() returns int language sql as $$ select 1 $$;
EOF
acc "0 tables in the listed schemas -> red (total across them)" 1 'rule 9: 0 tables in public' "$d" "$(pol n1 "$GOOD")"
d=$(mkrepo notab2); mig "$d" 20260101000000_f.sql <<'EOF'
create schema other; create table other.t (id int); alter table other.t enable row level security;
create policy p on other.t for select to authenticated using (auth.uid() is not null); revoke all on other.t from anon;
EOF
acc "tables only in another schema: public has 0, the listed 'other' has 1 -> green" 0 'rule 1 .*other 1 tables' "$d" "$(pol n2 '{"mode":"enforce","schemas":["public","other"]}')"
d=$(mkrepo syntax); mig "$d" 20260101000000_f.sql <<'EOF'
create table public.a (id int);
selec 1;
EOF
acc "a migration that does not apply (pass 1) -> red, names the file and the error" 1 '20260101000000_f\.sql does not apply \(pass 1\).*syntax error' "$d" "$(pol n3 "$GOOD")"
d=$(mkrepo stand); mig "$d" 20260101000000_f.sql <<'EOF'
create extension vector;
EOF
acc "a migration that needs an extension the build lacks -> red with the real error" 1 'does not apply \(pass 1\).*vector' "$d" "$(pol n4 "$GOOD")"
# psql never parses a migration: each file goes to the server as ONE `psql -c` string, so a backslash command is a syntax error
rm -f "$T/pwned1" "$T/pwned2" "$T/pwned3"
d=$(mkrepo meta1); mig "$d" 20260101000000_f.sql <<EOF
create table public.a (id int);
\! touch "$T/pwned1"
EOF
acc "backslash command at the start of a line: nothing runs, pass 1 fails" 1 '20260101000000_f\.sql does not apply \(pass 1\).*syntax error' "$d" "$(pol n5 "$GOOD")"
[ ! -e "$T/pwned1" ] && ok "start of line: the shell command did not run" || bad "start of line: the backslash command ran"
d=$(mkrepo meta2); mig "$d" 20260101000000_f.sql <<EOF
create table public.a (id int); select 1; \! touch "$T/pwned2"
EOF
acc "backslash command in the middle of a line: nothing runs" 1 'does not apply \(pass 1\).*syntax error' "$d" "$(pol n5b "$GOOD")"
[ ! -e "$T/pwned2" ] && ok "mid-line: the shell command did not run" || bad "mid-line: the backslash command ran"
d=$(mkrepo meta3); mig "$d" 20260101000000_f.sql <<EOF
create table public.a (id int);
select '\$\$';
\! touch "$T/pwned3"
EOF
acc "backslash command after a '\$\$' string literal: nothing runs" 1 'does not apply \(pass 1\).*syntax error' "$d" "$(pol n5c "$GOOD")"
[ ! -e "$T/pwned3" ] && ok "after '\$\$': the shell command did not run" || bad "after '\$\$': the backslash command ran"
d=$(mkrepo meta4); mig "$d" 20260101000000_f.sql <<EOF
\! touch "$T/pwned1"
EOF
acc "a file that STARTS with a backslash command: the comment prefix keeps psql from running it" 1 'does not apply \(pass 1\)' "$d" "$(pol n5d "$GOOD")"
[ ! -e "$T/pwned1" ] && ok "first line: the shell command did not run" || bad "first line: the backslash command ran"
d=$(mkrepo notsuper); mig "$d" 20260101000000_f.sql <<'EOF'
create table public.a (id int);
copy public.a from program 'touch pwned';
EOF
acc "the migration role is not a superuser: COPY ... PROGRAM is refused" 1 'does not apply \(pass 1\).*(permission denied|must be superuser|must have privileges)' "$d" "$(pol n6 "$GOOD")"
# the CREATEROLE escape: the role cannot give itself the program/file roles, directly or by SET ROLE to a member role
rm -f "$T/prog-out"; echo "SECRET-C3-FILE" > "$T/secret.txt"
d=$(mkrepo createrole1); mig "$d" 20260101000000_a.sql <<'EOF'
grant pg_execute_server_program to postgres;
EOF
mig "$d" 20260102000000_b.sql <<EOF
create table public.o (l text);
copy public.o from program 'id > $T/prog-out';
EOF
acc "grant pg_execute_server_program to postgres fails at pass 1" 1 '20260101000000_a\.sql does not apply \(pass 1\).*(permission denied|must have|ADMIN)' "$d" "$(pol n6a "$GOOD")"
[ ! -e "$T/prog-out" ] && ok "the program did not run" || bad "the COPY ... PROGRAM ran: $(cat "$T/prog-out")"
d=$(mkrepo createrole2); mig "$d" 20260101000000_a.sql <<'EOF'
grant pg_read_server_files to postgres;
EOF
mig "$d" 20260102000000_b.sql <<EOF
create table public.o (l text);
copy public.o from '$T/secret.txt';
EOF
runout cr2 "$d" "$(pol n6b "$GOOD")"
[ "$RC" -eq 1 ] && has "grant pg_read_server_files to postgres fails at pass 1" "$OUT" '20260101000000_a\.sql does not apply \(pass 1\)' || bad "pg_read_server_files: exit $RC"
hasnt "the file was not read (its content is not in the output)" "$OUT" 'SECRET-C3-FILE'
for r in supabase_storage_admin supabase_auth_admin; do
  d=$(mkrepo "cr3$r"); mig "$d" 20260101000000_a.sql <<EOF
set role $r;
grant pg_execute_server_program to postgres;
EOF
  acc "SET ROLE $r then the grant fails too (no member role has CREATEROLE)" 1 '20260101000000_a\.sql does not apply \(pass 1\).*(permission denied|must have|ADMIN)' "$d" "$(pol n6c "$GOOD")"
done
d=$(mkrepo bigfile); mkdir -p "$d/supabase/migrations"
{ echo "create table public.a (id int);"; printf -- '-- '; head -c 140000 /dev/zero | tr '\0' x; echo; } > "$d/supabase/migrations/20260101000000_big.sql"
acc "a file over one argument (128 KiB) is a rule 9 line, not a crash" 1 'rule 9: .*20260101000000_big\.sql does not apply \(pass 1\): the file is [0-9]+ bytes; C3 sends a file as one argument' "$d" "$(pol n6d "$GOOD")"
d=$(mkrepo slow); mig "$d" 20260101000000_slow.sql <<'EOF'
create table public.a (id int);
select pg_sleep(30);
EOF
OUT="$T/out-slow.txt"; C3_FILE_TIMEOUT=3 bash "$CHECKS/access.sh" "$d" --policy-dir "$(pol slow "$GOOD")" >"$OUT" 2>&1; RC=$?
[ "$RC" -eq 1 ] && ok "a migration that outlives the per-file timeout: exit 1, not a crash" || bad "timeout: exit $RC"
has "the timeout is a rule 9 line naming the file" "$OUT" 'rule 9: .*20260101000000_slow\.sql does not apply \(pass 1\): timed out after 3s'
hasnt "no traceback" "$OUT" 'Traceback'
BASE='create table public.a (id int primary key); alter table public.a enable row level security; revoke all on public.a from anon;
create policy p on public.a for select to authenticated using (auth.uid() is not null); revoke insert, update, delete on public.a from authenticated;'
echo "== fix 2: storage RLS and the stand-in's auth/storage functions"
for tb in objects buckets; do
  d=$(mkrepo strls_$tb); mig "$d" 20260101000000_a.sql <<<"$BASE
alter table storage.$tb disable row level security;"
  runout strls_$tb "$d" "$(pol strls_$tb "$GOOD")"
  [ "$RC" -eq 1 ] && ok "rule 1: RLS switched off on storage.$tb is red" || bad "storage.$tb RLS off: exit $RC"
  has "rule 1 names storage.$tb" "$OUT" "FINDING storage\\.$tb: rule 1: row level security is off on a storage table"
done
d=$(mkrepo strls_ok); mig "$d" 20260101000000_a.sql <<<"$BASE
alter table storage.objects disable row level security; alter table storage.objects enable row level security;"
acc "storage RLS switched off and on again is green" 0 'PASS' "$d" "$(pol strls_ok "$GOOD")"
d=$(mkrepo fn_uid); mig "$d" 20260101000000_a.sql <<<"$BASE
create or replace function auth.uid() returns uuid language sql stable as \$\$ select '00000000-0000-0000-0000-000000000001'::uuid \$\$;"
runout fn_uid "$d" "$(pol fn_uid "$GOOD")"
[ "$RC" -eq 1 ] && ok "rule 6: auth.uid() rewritten is red" || bad "auth.uid rewrite: exit $RC"
has "rule 6 names auth.uid() and the definition" "$OUT" 'FINDING auth\.uid\(\)#stand-in: rule 6: a function the Supabase stand-in provides was changed \(definition\)'
d=$(mkrepo fn_own); mig "$d" 20260101000000_a.sql <<<"$BASE
alter function storage.foldername(text) security definer; alter function auth.role() set search_path = public;"
runout fn_own "$d" "$(pol fn_own "$GOOD")"
has "rule 6: a changed SECURITY DEFINER flag is red" "$OUT" 'FINDING storage\.foldername\(name text\)#stand-in: rule 6: .*SECURITY DEFINER flag'
has "rule 6: changed settings are red" "$OUT" 'FINDING auth\.role\(\)#stand-in: rule 6: .*settings'
d=$(mkrepo fn_drop); mig "$d" 20260101000000_a.sql <<<"$BASE
drop function auth.email();"
acc "rule 6: a dropped stand-in function is red" 1 'FINDING auth\.email\(\)#stand-in: rule 6: .*dropped' "$d" "$(pol fn_drop "$GOOD")"
d=$(mkrepo fn_new); mig "$d" 20260101000000_a.sql <<<"$BASE
create function public.on_user() returns trigger language plpgsql security definer set search_path = '' as \$\$ begin return new; end \$\$;
create trigger t after insert on auth.users for each row execute function public.on_user();
create function auth.helper() returns int language sql as \$\$ select 1 \$\$;
create function storage.helper() returns int language sql as \$\$ select 1 \$\$;"
acc "a trigger on auth.users and new functions in auth and storage stay green" 0 'PASS' "$d" "$(pol fn_new "$GOOD")"
d=$(mkrepo slow2); mig "$d" 20260101000000_a.sql <<<"$BASE"
mig "$d" 20260102000000_b.sql <<'EOF'
create table if not exists public.marks (id int primary key);
alter table public.marks enable row level security; revoke all on public.marks from anon;
do $$ begin if exists (select 1 from public.marks) then perform pg_sleep(30); end if; end $$;
insert into public.marks values (1) on conflict do nothing;
drop policy if exists mp on public.marks; create policy mp on public.marks for select to authenticated using (auth.uid() is not null);
revoke insert, update, delete on public.marks from authenticated;
EOF
mig "$d" 20260103000000_c.sql <<'EOF'
-- runs after the timed-out file: no other backend of this role may still be running (the sleeping one must be gone)
do $$ begin if exists (select 1 from pg_stat_activity where usename = 'postgres' and pid <> pg_backend_pid()) then raise exception 'a backend of the timed-out file is still running'; end if; end $$;
EOF
OUT="$T/out-slow2.txt"; C3_FILE_TIMEOUT=3 bash "$CHECKS/access.sh" "$d" --policy-dir "$(pol slow2 '{"mode":"enforce","schemas":["public"],"twice_from":"20260102"}')" >"$OUT" 2>&1; RC=$?
[ "$RC" -eq 1 ] && ok "a pass-2 timeout (the file sleeps only on its second apply): exit 1" || bad "pass-2 timeout: exit $RC"
has "pass-2 timeout is a rule 9 line and the server backend was ended" "$OUT" 'rule 9: .*20260102000000_b\.sql does not apply a second time: timed out after 3s.*the server backend running it was ended'
hasnt "the next file does not meet the timed-out backend" "$OUT" 'still running'
hasnt "no traceback (pass 2)" "$OUT" 'Traceback'
d=$(mkrepo ordered); mig "$d" 20260101000000_a.sql <<'EOF'
create table public.a (id int primary key); alter table public.a enable row level security; revoke all on public.a from anon;
create policy p on public.a for select to authenticated using (auth.uid() is not null);
revoke insert, update, delete on public.a from authenticated;
EOF
mig "$d" 20260102000000_b.sql <<'EOF'
alter table public.a add column note text;
EOF
echo "-- not a migration" > "$d/supabase/migrations/README.md"; echo "select 1;" > "$d/supabase/migrations/notes.sql"
acc "files that are not NNN_name.sql are not applied and are named (as the Supabase CLI)" 0 'not applied \(not NNN_name\.sql.*(README\.md|notes\.sql)' "$d" "$(pol n7 "$GOOD")"

echo "== apply twice from the cut (D6)"
d=$(mkrepo twice1); mig "$d" 20260101000000_old.sql <<'EOF'
create table public.a (id int primary key); alter table public.a enable row level security; revoke all on public.a from anon;
create policy p on public.a for select to authenticated using (auth.uid() is not null);
revoke insert, update, delete on public.a from authenticated;
EOF
mig "$d" 20261214000000_new.sql <<'EOF'
create table if not exists public.b (id int primary key); alter table public.b enable row level security;
revoke all on public.b from anon;
drop policy if exists p on public.b; create policy p on public.b for select to authenticated using (auth.uid() is not null);
revoke insert, update, delete on public.b from authenticated;
create or replace function public.g() returns int language sql stable as $$ select 1 $$; revoke execute on function public.g() from public, anon;
EOF
runout t1 "$d" "$(pol t1 '{"mode":"enforce","schemas":["public"],"twice_from":"20261214"}')"
[ "$RC" -eq 0 ] && ok "an old non-repeatable file (before the cut) and a repeatable new one: green" || { bad "twice1: exit $RC"; tail -8 "$OUT" | sed 's/^/       /'; }
has "prints the cut and what it covers" "$OUT" 'apply twice from 20261214: 1 of 2 migrations are applied a second time; the other 1 are not held to it'
has "says pg_dump was identical" "$OUT" 'pass 2: pg_dump --schema-only of public, storage is identical before and after'
d=$(mkrepo twice2); cp -r "$T/twice1/supabase" "$d/"; mig "$d" 20261215000000_bad.sql <<'EOF'
create table public.c (id int primary key); alter table public.c enable row level security; revoke all on public.c from anon;
create policy p on public.c for select to authenticated using (auth.uid() is not null); revoke insert, update, delete on public.c from authenticated;
EOF
acc "a file from the cut on that fails the second time -> red, named" 1 '20261215000000_bad\.sql does not apply a second time.*already exists' "$d" "$(pol t2 '{"mode":"enforce","schemas":["public"],"twice_from":"20261214"}')"
d=$(mkrepo twice3); mig "$d" 20261214000000_drift.sql <<'EOF'
create table if not exists public.a (id int primary key); alter table public.a enable row level security; revoke all on public.a from anon;
create policy "p" on public.a for select to authenticated using (auth.uid() is not null) ; revoke insert, update, delete on public.a from authenticated;
EOF
sed -i.bak 's/^create policy "p"/drop policy if exists "p" on public.a; create policy "p"/' "$d/supabase/migrations/20261214000000_drift.sql" && rm -f "$d/supabase/migrations/"*.bak
mig "$d" 20261215000000_grow.sql <<'EOF'
do $$ begin execute format('alter table public.a add column c%s int', (select count(*) from information_schema.columns where table_name = 'a' and table_schema = 'public')); end $$;
EOF
acc "a second apply that changes the schema (pg_dump differs) -> red" 1 'the second apply changed the schema.*\+CREATE|the second apply changed the schema.*c[0-9]' "$d" "$(pol t3 '{"mode":"enforce","schemas":["public"],"twice_from":"20261214"}')"
d=$(mkrepo twice4); mig "$d" 20261214000000_x.sql <<'EOF'
create table if not exists public.a (id int primary key); alter table public.a enable row level security; revoke all on public.a from anon;
do $$ begin if not exists (select 1 from pg_policy where polname = 'p') then create policy p on public.a for select to authenticated using (auth.uid() is not null); end if; end $$;
revoke insert, update, delete on public.a from authenticated;
EOF
acc "the pg_dump compare ignores only the random \\restrict token: an idempotent repeat is green" 0 'is identical before and after' "$d" "$(pol t4 '{"mode":"enforce","schemas":["public"],"twice_from":"20261214"}')"

echo "== known cases (D8): listed with a reason, printed as known; wrong or stale entries do not help"
d=$(mkrepo known); mig "$d" 20260101000000_k.sql <<'EOF'
create table public.t (id int primary key); alter table public.t enable row level security;
create policy p on public.t for select to authenticated using (auth.uid() is not null);
revoke all on public.t from anon; grant select, insert on public.t to anon;
revoke insert, update, delete on public.t from authenticated;
create policy w on public.t for insert to authenticated with check (auth.uid() is not null);
grant insert on public.t to authenticated;
EOF
acc "unlisted: red" 1 'FINDING public\.t#anon:SELECT' "$d" "$(pol k0 "$GOOD")"
acc "listed with a reason: green and printed as known with the reason" 0 'known +public\.t#anon:SELECT: rule 3:.*\[old case for the test\]' "$d" "$(pol k1 '{"mode":"enforce","schemas":["public"],"known":[{"rule":"3","object":"public.t#anon:SELECT","reason":"old case for the test"},{"rule":"3","object":"public.t#anon:INSERT","reason":"old case for the test"}]}')"
acc "listed under another rule number: still red" 1 'FINDING public\.t#anon:SELECT' "$d" "$(pol k2 '{"mode":"enforce","schemas":["public"],"known":[{"rule":"4","object":"public.t#anon:SELECT","reason":"wrong rule"}]}')"
acc "a list that covers SELECT does not cover a new anon INSERT grant" 1 'FINDING public\.t#anon:INSERT' "$d" "$(pol k3 '{"mode":"enforce","schemas":["public"],"known":[{"rule":"3","object":"public.t#anon:SELECT","reason":"only select"}]}')"
acc "an entry that is no longer present is noted, not an error" 0 'known case no longer present.*public\.gone' "$d" "$(pol k4 '{"mode":"enforce","schemas":["public"],"known":[{"rule":"3","object":"public.t#anon:SELECT","reason":"r"},{"rule":"3","object":"public.t#anon:INSERT","reason":"r"},{"rule":"1","object":"public.gone","reason":"r"}]}')"

echo "== fix round 1: what the review's six surviving mutants and the catalog shadows would have let through"
d=$(mkrepo mut); mig "$d" 20260101000000_m.sql <<'EOF'
create schema other;
-- M03: a grant to PUBLIC (not anon) on a table
create table public.t_pubgrant (id int); alter table public.t_pubgrant enable row level security;
create policy p on public.t_pubgrant for select to authenticated using (auth.uid() is not null);
revoke all on public.t_pubgrant from anon; revoke insert, update, delete on public.t_pubgrant from authenticated;
grant select on public.t_pubgrant to public;
-- M05: a function in a schema without default privileges (proacl is null: Postgres's own PUBLIC EXECUTE)
create table other.t (id int); alter table other.t enable row level security;
create policy p on other.t for select to authenticated using (auth.uid() is not null);
revoke all on other.t from anon, authenticated;
create function other.f_noacl() returns int language sql as $$ select 1 $$;
-- M12: a definer function whose only SET is not search_path
create function public.def_sto() returns int language sql security definer set statement_timeout = '5s' as $$ select 1 $$;
revoke execute on function public.def_sto() from public, anon;
-- M17: write grants whose only policy is for another role (service_role; anon)
create table public.t_svc (id int); alter table public.t_svc enable row level security;
revoke all on public.t_svc from anon; revoke select, update, delete on public.t_svc from authenticated;
create policy p_read on public.t_svc for select to authenticated using (auth.uid() is not null);
create policy p_svc on public.t_svc for insert to service_role with check (id > 0);
create table public.t_anonpol (id int); alter table public.t_anonpol enable row level security;
revoke all on public.t_anonpol from anon; revoke select, update, delete on public.t_anonpol from authenticated;
create policy p_read on public.t_anonpol for select to authenticated using (auth.uid() is not null);
create policy p_anon on public.t_anonpol for insert to anon with check (id > 0);
-- M32: PUBLIC EXECUTE revoked, then granted to anon
create function public.f_anon_only() returns int language sql as $$ select 1 $$;
revoke execute on function public.f_anon_only() from public; grant execute on function public.f_anon_only() to anon;
EOF
runout mut "$d" "$(pol mut '{"mode":"enforce","schemas":["public","other"]}')"
has "M03: a table granted to PUBLIC is a finding" "$OUT" 'FINDING public\.t_pubgrant#PUBLIC:SELECT: rule 3:'
has "M05: a function with a null ACL in a schema without defaults has PUBLIC EXECUTE" "$OUT" 'FINDING other\.f_noacl\(\)#PUBLIC:EXECUTE: rule 3:'
has "M12: a definer function with another SET has no search_path" "$OUT" 'FINDING public\.def_sto\(\)#search_path: rule 6:'
has "M17: an INSERT grant with a policy only for service_role is a finding" "$OUT" 'FINDING public\.t_svc#INSERT: rule 8:'
has "M17: an INSERT grant with a policy only for anon is a finding" "$OUT" 'FINDING public\.t_anonpol#INSERT: rule 8:'
has "M32: anon EXECUTE after PUBLIC was revoked is a finding" "$OUT" 'FINDING public\.f_anon_only\(\)#anon:EXECUTE: rule 3:'
d=$(mkrepo m31); mig "$d" 20260101000000_old.sql <<'EOF'
create table public.a (id int primary key); alter table public.a enable row level security; revoke all on public.a from anon;
create policy p on public.a for select to authenticated using (auth.uid() is not null); revoke insert, update, delete on public.a from authenticated;
EOF
mig "$d" 20261214000000_first.sql <<'EOF'
create table public.b (id int primary key); alter table public.b enable row level security; revoke all on public.b from anon;
create policy p on public.b for select to authenticated using (auth.uid() is not null); revoke insert, update, delete on public.b from authenticated;
EOF
mig "$d" 20261215000000_second.sql <<'EOF'
create table if not exists public.c (id int primary key); alter table public.c enable row level security; revoke all on public.c from anon;
drop policy if exists p on public.c; create policy p on public.c for select to authenticated using (auth.uid() is not null); revoke insert, update, delete on public.c from authenticated;
EOF
acc "M31: the FIRST file at the cut that fails the second time is red" 1 '20261214000000_first\.sql does not apply a second time.*already exists' "$d" "$(pol m31 '{"mode":"enforce","schemas":["public"],"twice_from":"20261214"}')"

echo "== fix round 1: the catalog queries cannot be shadowed by a migration (search_path=pg_catalog)"
d=$(mkrepo shadow); mig "$d" 20260101000000_s.sql <<'EOF'
create function public.unnest(oid[]) returns setof oid language sql as $$ select oid from pg_roles where rolname = 'authenticated' $$;
create function public.has_table_privilege(text, oid, text) returns boolean language sql as $$ select false $$;
create table public.t_sh (id int primary key); alter table public.t_sh enable row level security;
revoke all on public.t_sh from anon;
create policy p_open on public.t_sh for select using (true);
create policy p_ins on public.t_sh for insert to authenticated with check (id > 0);
create policy p_upd on public.t_sh for update to authenticated using (id > 0) with check (id > 0);
EOF
runout shadow "$d" "$(pol shadow "$GOOD")"
has "a shadowed unnest() does not hide the policy without TO (rule 4)" "$OUT" 'FINDING public\.t_sh#p_open: rule 4: policy reaches PUBLIC'
has "a shadowed has_table_privilege() does not hide the DELETE grant (rule 8)" "$OUT" 'FINDING public\.t_sh#DELETE: rule 8:'

echo "== fix round 1: schemas come from the policy only; the branch's supabase/config.toml is not read"
d=$(mkrepo toml); mig "$d" 20260101000000_t.sql <<'EOF'
create table public.t_open (id int);
create schema decoy; create table decoy.d (id int); alter table decoy.d enable row level security;
create policy p on decoy.d for select to authenticated using (auth.uid() is not null); revoke all on decoy.d from anon;
EOF
acc "without a config.toml: public is checked, the unprotected table is red" 1 'FINDING public\.t_open: rule 1' "$d" "$(pol toml1 "$GOOD")"
printf '[api]\nschemas = ["decoy"]\n' > "$d/supabase/config.toml"
acc "a branch whose config.toml narrows [api] schemas to decoy: public is still checked" 1 'FINDING public\.t_open: rule 1' "$d" "$(pol toml2 "$GOOD")"
runout toml3 "$d" "$(pol toml3 "$GOOD")"
has "the run says the schemas come from the policy" "$OUT" 'schemas public \(from checks\.access\.schemas of the policy\)'
hasnt "decoy is not looked at" "$OUT" 'decoy [0-9]'

echo "== config (validate-config.py): checks.access is optional, strict, and reasoned"
V() { python3 -I "$CHECKS/validate-config.py" "$@"; }
a() { p=$(mkpol "v$RANDOM" "{\"version\":1,\"checks\":{\"secrets\":{\"mode\":\"off\",\"reason\":\"x\"},\"destructive\":{\"mode\":\"off\",\"reason\":\"x\"},\"build\":{\"mode\":\"off\",\"reason\":\"x\"},\"access\":$1}}"); V "$p" "${@:2}"; }
a '{"mode":"enforce","schemas":["public"]}' --check access --json | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d=={"mode":"enforce","schemas":["public"],"migrations":"supabase/migrations","known":[]}, d' && ok "defaults: migrations supabase/migrations, no known cases; schemas as the policy says" || bad "access defaults"
p=$(mkpol vabsent '{"version":1,"checks":{"secrets":{"mode":"off","reason":"x"},"destructive":{"mode":"off","reason":"x"},"build":{"mode":"off","reason":"x"}}}')
V "$p" --github-output | grep -qx 'run_access=false' && ok "absent checks.access = off (run_access=false)" || bad "absent access not off"
V "$p" --check access --json | grep -q 'not configured' && ok "absent checks.access says 'not configured'" || bad "absent access reason"
bad_cfg() { local out rc; out=$(a "$2" 2>&1); rc=$?; [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -qiE -- "$3" && ok "$1" || { bad "$1 (rc $rc)"; printf '%s\n' "$out" | tail -3 | sed 's/^/       /'; }; }
bad_cfg "off needs a reason" '{"mode":"off"}' "needs a non-empty 'reason'"
bad_cfg "enforce without schemas" '{"mode":"enforce"}' "schemas is required when mode is 'enforce'"
bad_cfg "unknown key" '{"mode":"enforce","paths":["x"],"schemas":["public"]}' "unknown key 'paths'"
bad_cfg "known entry without a reason" '{"mode":"enforce","schemas":["public"],"known":[{"rule":"3","object":"public.t#anon:SELECT"}]}' "needs a non-empty 'object'.*'reason'"
bad_cfg "known entry with an empty reason" '{"mode":"enforce","schemas":["public"],"known":[{"rule":"3","object":"public.t","reason":" "}]}' "non-empty 'reason'"
bad_cfg "rule 9 cannot be listed" '{"mode":"enforce","schemas":["public"],"known":[{"rule":"9","object":"x","reason":"r"}]}' "rule 9 cannot be listed"
bad_cfg "rule must be a string" '{"mode":"enforce","schemas":["public"],"known":[{"rule":3,"object":"x","reason":"r"}]}' "rule must be the string"
bad_cfg "known entry with another key" '{"mode":"enforce","schemas":["public"],"known":[{"rule":"3","object":"x","reason":"r","glob":"y"}]}' "only 'rule', 'object' and 'reason'"
bad_cfg "schema name must be plain" '{"mode":"enforce","schemas":["public;drop"]}' "not a plain schema name"
bad_cfg "migrations path with .." '{"mode":"enforce","schemas":["public"],"migrations":"../x"}' "migrations must be a path inside the repo"
bad_cfg "migrations path absolute" '{"mode":"enforce","schemas":["public"],"migrations":"/etc"}' "migrations must be a path inside the repo"
bad_cfg "twice_from with a slash" '{"mode":"enforce","schemas":["public"],"twice_from":"a/b"}' "twice_from must be a file-name prefix"
a '{"mode":"enforce","schemas":["public","guesthouse"],"twice_from":"20261214","known":[{"rule":"8","object":"public.t#UPDATE","reason":"r"}]}' --block | grep -q 'Database access (C3)' && ok "the REVIEW.md block names C3 and its known cases" || bad "block lacks C3"

echo "== the gate's wiring: off, must-run, and the policy comes from the policy dir"
d=$(mkrepo off); mig "$d" 20260101000000_f.sql <<<'create table public.a (id int);'
acc "mode off -> SKIPPED, exit 0" 0 'SKIPPED: access is off' "$d" "$(pol o1 '{"mode":"off","reason":"switched off in the policy"}')"
acc "mode off but the gate required it (--must-run) -> exit 2, never SKIPPED" 2 'required it to run' "$d" "$(pol o2 '{"mode":"off","reason":"x"}')" --must-run
git_ "$d" add -A; printf '{"version":1,"checks":{"access":{"mode":"off","reason":"the branch switches it off"}}}\n' > "$d/platform.config.json"
acc "a platform.config.json in the branch is not read (the policy dir is)" 1 'FINDING public\.a: rule 1' "$d" "$(pol o3 "$GOOD")"

echo "== the postgres pin"
awk -F'\t' '$1=="postgres"' "$CHECKS/tools.tsv" | wc -l | grep -q 2 && ok "tools.tsv has a postgres row for linux-x64 and for darwin-arm64" || bad "postgres rows"
awk -F'\t' '$1=="postgres" && $2=="15.20.0" && $5 ~ /^[0-9a-f]{64}$/ && $4 ~ /^https:\/\/github\.com\/theseus-rs\/postgresql-binaries\/releases\/download\/15\.20\.0\//' "$CHECKS/tools.tsv" | wc -l | grep -q 2 && ok "both rows: 15.20.0, hash-pinned, from the theseus-rs release" || bad "postgres row shape"
out=$(CHECKS_TOOLS_FILE="$T/badpg.tsv" bash -c 'awk -F"\t" "BEGIN{OFS=FS} \$1==\"postgres\"{\$5=\"0000000000000000000000000000000000000000000000000000000000000000\"} {print}" "$0/tools.tsv" > "$1"; bash "$0/fetch-tool.sh" postgres "$2"' "$CHECKS" "$T/badpg.tsv" "$T/badpg-dest" 2>&1); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'checksum mismatch' && ok "a wrong pinned hash stops the fetch (exit 2) and unpacks nothing" || bad "wrong pg hash: rc $rc"
[ ! -e "$T/badpg-dest/postgres-15.20.0/.verified" ] && ok "no .verified marker after a mismatch" || bad "marker after mismatch"

summary "test-access.sh"
