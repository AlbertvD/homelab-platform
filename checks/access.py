#!/usr/bin/env python3
"""C3 database access: apply the repo's migrations to a throwaway Postgres and judge the applied end state.

  access.py <repo-dir> <cfg-json> <postgres-bin-dir> <work-dir>

<cfg-json> is checks.access of the POLICY (the default branch's platform.config.json), never of the branch under test;
its `schemas` is required: nothing the branch carries (not its supabase/config.toml either) decides what is checked.
The Postgres is a pinned build (checks/tools.tsv) started as the job user on a unix socket in <work-dir>; no TCP, no
Docker, no sudo. checks/access-standin.sql gives it what Supabase provides (roles, auth, storage, extensions, default
privileges). The migrations run as the role `postgres`, which is neither a superuser nor CREATEROLE (the one deliberate difference
from Supabase: with CREATEROLE a migration could grant itself pg_execute_server_program and run shell commands). Each file
is sent to the server as one `psql -c` string, so psql never sees a backslash command. Every catalog query runs with
search_path=pg_catalog, so a migration cannot shadow a catalog function.

Rules (on the catalog of the applied end state, not on SQL text), in the exposed schemas; storage too for 4 and 5:
  1 RLS is enabled on every table.                       (FORCE RLS is not required.)
  2 Every RLS table has at least one policy.
  3 No grant to anon or PUBLIC on a table, view, sequence, column or function (trigger functions are exempt: they cannot
    be called through the API). PUBLIC EXECUTE counts: Postgres grants it by default and REVOKE is the fix.
  4 No policy that reaches PUBLIC or anon (no TO, TO public, TO anon), in the exposed schemas and on storage;
    no storage bucket with public = true.
  5 No policy USING (true) / WITH CHECK (true), in the exposed schemas and on storage.
  6 Every SECURITY DEFINER function sets search_path ('' or a list) and is not executable by PUBLIC or anon
    (a trigger function is exempt from the execute part).
  7 Every view has security_invoker on.
  8 A write grant (INSERT, UPDATE, DELETE) to authenticated on an RLS table needs a permissive policy for that command
    that reaches authenticated; otherwise the write is refused silently (the T24 lesson).
  9 Something was checked: at least one migration, at least one table in the listed schemas (total), and every
    migration applies. With checks.access.twice_from: every migration from that cut on applies a second time and
    pg_dump --schema-only of the listed schemas and storage is identical before and after. Rule 9 cannot be listed.
Known cases: checks.access.known = [{rule, object, reason}]; `object` is the key printed before each finding.
Exit 0 passed, 1 findings (or a migration that does not apply), 2 could not check.
"""
import difflib, json, os, re, shutil, signal, subprocess, sys, time

IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*$")
MIGRATION = re.compile(r"(\d+)_.*\.sql$")
RULES = {"1": "RLS is enabled on every table", "2": "every RLS table has a policy",
         "3": "no grant to anon or PUBLIC", "4": "no policy or bucket open to anon or PUBLIC",
         "5": "no policy USING (true) or WITH CHECK (true)", "6": "SECURITY DEFINER functions are locked down",
         "7": "views use security_invoker", "8": "a write grant to authenticated has a policy for that command",
         "9": "something was checked and every migration applies"}
HERE = os.path.dirname(os.path.abspath(__file__))
STANDIN = os.path.join(HERE, "access-standin.sql")
SUPERUSER, MIGRATOR = "supabase_admin", "postgres"
ARG_MAX = 128 * 1024 - 1   # Linux: one argument (MAX_ARG_STRLEN) is at most 131072 bytes with its NUL
FILE_TIMEOUT = int(os.environ.get("C3_FILE_TIMEOUT", "300"))   # seconds per migration file (the env var is for the self-test)


def stop(msg):
    print(f"COULD NOT CHECK: {msg}", file=sys.stderr)
    sys.exit(2)


class Pg:
    def __init__(self, bindir, work):
        self.bin, self.work = bindir, work
        self.data, self.sock, self.log = (os.path.join(work, n) for n in ("data", "sock", "postgres.log"))
        self.env = {"PATH": f"{bindir}:/usr/bin:/bin", "LANG": "C", "LC_ALL": "C", "HOME": work, "TMPDIR": work,
                    "PGCONNECT_TIMEOUT": "10", "PGOPTIONS": "-c client_min_messages=warning"}
        self.started = False

    def run(self, cmd, timeout=300, **kw):
        return subprocess.run(cmd, env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              universal_newlines=True, timeout=timeout, **kw)

    def start(self):
        os.makedirs(self.sock, mode=0o700)
        if len(self.sock) > 90:
            stop(f"the socket directory path is {len(self.sock)} characters; a unix socket path may not be longer than about 100 (shorten TMPDIR)")
        r = self.run([f"{self.bin}/initdb", "-D", self.data, "-U", SUPERUSER, "-A", "trust", "--no-locale", "-E", "UTF8", "--no-sync"])
        if r.returncode: stop(f"initdb failed: {r.stderr.strip()[-400:]}")
        opts = (f"-c listen_addresses= -c unix_socket_directories={self.sock} -c fsync=off -c synchronous_commit=off "
                "-c full_page_writes=off -c max_connections=20 -c shared_buffers=32MB -c dynamic_shared_memory_type=mmap "
                "-c wal_level=minimal -c max_wal_senders=0 -c autovacuum=off -c logging_collector=off")
        r = self.run([f"{self.bin}/pg_ctl", "-D", self.data, "-l", self.log, "-w", "-t", "60", "-o", opts, "start"])
        if r.returncode:
            tail = open(self.log, errors="replace").read()[-600:] if os.path.exists(self.log) else ""
            stop(f"postgres did not start: {r.stderr.strip()[-300:]} {tail}")
        self.started = True

    def stop(self):
        if self.started:
            try: self.run([f"{self.bin}/pg_ctl", "-D", self.data, "-m", "immediate", "-w", "-t", "30", "stop"], timeout=60)
            except Exception: pass
            self.started = False

    def psql(self, user, sql=None, file=None, timeout=300, stmt_timeout_ms=0, catalog=False):
        cmd = [f"{self.bin}/psql", "-X", "-q", "-h", self.sock, "-U", user, "-d", "postgres", "-v", "ON_ERROR_STOP=1", "-At"]
        env = dict(self.env)
        if stmt_timeout_ms: env["PGOPTIONS"] += f" -c statement_timeout={stmt_timeout_ms}"
        if catalog: env["PGOPTIONS"] += " -c search_path=pg_catalog"   # a migration cannot shadow what the rules call
        cmd += ["-c", sql] if sql is not None else ["-f", file]
        return subprocess.run(cmd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              universal_newlines=True, timeout=timeout)

    def migrate(self, path, timeout):
        """Run one migration file as MIGRATOR: the whole file is ONE string given to `psql -c`. The server parses it, so a
        backslash command is a syntax error, not a shell; the first line is a comment because a string that starts with a
        backslash is run by psql as a meta-command. One implicit transaction per file. -> (rc, stderr)."""
        data = b"-- C3\n" + open(path, "rb").read()
        if len(data) > ARG_MAX:
            return 1, f"the file is {len(data)} bytes; C3 sends a file as one argument and Linux allows {ARG_MAX} (split the migration)"
        if b"\0" in data: return 1, "the file contains a NUL byte"
        cmd = [os.fsencode(f"{self.bin}/psql"), b"-X", b"-q", b"-h", os.fsencode(self.sock), b"-U", MIGRATOR.encode(),
               b"-d", b"postgres", b"-v", b"ON_ERROR_STOP=1", b"-At", b"-c", data]
        env = dict(self.env); env["PGOPTIONS"] += " -c statement_timeout=120000"
        try:
            r = subprocess.run(cmd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               universal_newlines=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            # subprocess kills psql, not the server backend running the file: end it before anything else runs
            gone = self.end_backends()
            return 1, (f"timed out after {timeout}s (the check allows each file {timeout}s); "
                       + ("the server backend running it was ended" if gone else "the server backend running it did NOT end"))
        return r.returncode, r.stderr

    def end_backends(self):
        """Terminate every backend of the migration role and wait (up to 15 s) until none is left. -> True if gone."""
        count = f"select count(*) from pg_stat_activity where usename = '{MIGRATOR}' and pid <> pg_backend_pid()"
        for _ in range(30):
            r = self.psql(SUPERUSER, f"select pg_terminate_backend(pid) from pg_stat_activity where usename = '{MIGRATOR}' and pid <> pg_backend_pid(); {count}", catalog=True)
            if r.returncode == 0 and r.stdout.split()[-1:] == ["0"]: return True
            time.sleep(0.5)
        return False

    def query(self, sql):
        r = self.psql(SUPERUSER, f"select coalesce(jsonb_agg(t), '[]'::jsonb) from ({sql}) t", catalog=True)
        if r.returncode: stop(f"a catalog query failed: {r.stderr.strip()[-300:]}")
        return json.loads(r.stdout)

    def dump(self, schemas):
        cmd = [f"{self.bin}/pg_dump", "-h", self.sock, "-U", SUPERUSER, "-d", "postgres", "--schema-only"]
        for s in schemas: cmd += ["-n", s]
        r = self.run(cmd)
        if r.returncode: stop(f"pg_dump failed: {r.stderr.strip()[-300:]}")
        # the one thing pg_dump varies between two runs on the same database: since the 2025 security releases it
        # brackets the dump in "\restrict <random token>" / "\unrestrict <random token>"; the token is replaced
        return re.sub(r"^(\\(?:un)?restrict) \S+$", r"\1 TOKEN", r.stdout, flags=re.M)


def first_error(text):
    lines = [l for l in text.splitlines() if l.strip()]
    for i, l in enumerate(lines):
        if "ERROR" in l or "FATAL" in l: return " | ".join(x.strip() for x in lines[i:i + 3])[:400]
    return " | ".join(x.strip() for x in lines[-2:])[:400]


def sql_list(items):
    for s in items:
        if not IDENT.match(s): stop(f"schema name {s!r} is not a plain identifier")
    return "array[" + ",".join("'" + s + "'" for s in items) + "]::text[]"


EXT_NOT = "not exists (select 1 from pg_depend d where d.deptype = 'e' and d.classid = '{cls}'::regclass and d.objid = {oid})"


def collect(pg, schemas):
    S, SS = sql_list(schemas), sql_list(sorted(set(schemas) | {"storage"}))
    tables = pg.query(f"""select n.nspname s, c.relname o, c.relkind k, c.relrowsecurity rls, c.oid::int oid,
        (select count(*) from pg_policy p where p.polrelid = c.oid)::int npol, c.reloptions ro,
        has_table_privilege('authenticated', c.oid, 'INSERT') or has_any_column_privilege('authenticated', c.oid, 'INSERT') w_ins,
        has_table_privilege('authenticated', c.oid, 'UPDATE') or has_any_column_privilege('authenticated', c.oid, 'UPDATE') w_upd,
        has_table_privilege('authenticated', c.oid, 'DELETE') w_del
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = any({S}) and c.relkind in ('r','p','v','m','f','S') and {EXT_NOT.format(cls='pg_class', oid='c.oid')}
      order by 1, 2""")
    grants = pg.query(f"""select n.nspname s, c.relname o, null::text col, case a.grantee when 0 then 'PUBLIC' else r.rolname end who, a.privilege_type priv
      from pg_class c join pg_namespace n on n.oid = c.relnamespace, aclexplode(c.relacl) a left join pg_roles r on r.oid = a.grantee
      where n.nspname = any({S}) and c.relkind in ('r','p','v','m','f','S') and (a.grantee = 0 or r.rolname = 'anon')
        and {EXT_NOT.format(cls='pg_class', oid='c.oid')}
      union all
      select n.nspname, c.relname, t.attname, case a.grantee when 0 then 'PUBLIC' else r.rolname end, a.privilege_type
      from pg_attribute t join pg_class c on c.oid = t.attrelid join pg_namespace n on n.oid = c.relnamespace,
           aclexplode(t.attacl) a left join pg_roles r on r.oid = a.grantee
      where n.nspname = any({S}) and not t.attisdropped and c.relkind in ('r','p','v','m','f') and (a.grantee = 0 or r.rolname = 'anon')
        and {EXT_NOT.format(cls='pg_class', oid='c.oid')}
      order by 1, 2, 3, 4, 5""")
    funcs = pg.query(f"""select n.nspname s, p.proname o, pg_get_function_identity_arguments(p.oid) args, p.prosecdef definer,
        p.prorettype in ('trigger'::regtype, 'event_trigger'::regtype) trig, p.proconfig cfg,
        has_function_privilege('anon', p.oid, 'EXECUTE') anon_exec,
        (p.proacl is null or exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0 and a.privilege_type = 'EXECUTE')) public_exec,
        exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a join pg_roles r on r.oid = a.grantee
                where r.rolname = 'anon' and a.privilege_type = 'EXECUTE') anon_acl
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = any({S}) and {EXT_NOT.format(cls='pg_proc', oid='p.oid')} order by 1, 2, 3""")
    pols = pg.query(f"""select n.nspname s, c.relname o, p.polname name, p.polcmd cmd, p.polpermissive permissive,
        coalesce((select array_agg(case x when 0 then 'PUBLIC' else (select rolname from pg_roles where oid = x) end) from unnest(p.polroles) x), '{{}}') roles,
        pg_get_expr(p.polqual, p.polrelid) qual, pg_get_expr(p.polwithcheck, p.polrelid) wcheck
      from pg_policy p join pg_class c on c.oid = p.polrelid join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = any({SS}) order by 1, 2, 3""")
    buckets = pg.query("select id, name, public from storage.buckets where public order by id")
    srls = pg.query("select c.relname o, c.relrowsecurity rls from pg_class c join pg_namespace n on n.oid = c.relnamespace "
                    "where n.nspname = 'storage' and c.relname in ('buckets', 'objects') order by 1")
    return tables, grants, funcs, pols, buckets, srls


def stand_in_funcs(pg):
    """Definition, owner, SECURITY DEFINER and settings of every function the stand-in made in auth and storage."""
    rows = pg.query("""select n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' f,
        pg_get_functiondef(p.oid) def, pg_get_userbyid(p.proowner) owner, p.prosecdef definer, p.proconfig cfg
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('auth', 'storage') order by 1""")
    return {r["f"]: r for r in rows}


def judge(schemas, tables, grants, funcs, pols, buckets, storage_rls=(), fn_before=None, fn_after=None):
    """-> (findings [(rule, key, detail)], looked {rule: text})"""
    F, L = [], {}
    tabs = [t for t in tables if t["k"] in ("r", "p")]
    per = lambda items, label, ss=schemas: ", ".join(f"{s} {sum(1 for i in items if i['s'] == s)} {label}" for s in ss)
    key = lambda x: f"{x['s']}.{x['o']}"
    L["1"] = L["2"] = per(tabs, "tables")
    for t in tabs:
        if not t["rls"]: F.append(("1", key(t), "row level security is off"))
        elif t["npol"] == 0: F.append(("2", key(t), "RLS is on and the table has no policy (everything is denied)"))
    L["1"] += f"; storage {len(storage_rls)} of buckets, objects"
    for t in storage_rls:
        if not t["rls"]: F.append(("1", f"storage.{t['o']}", "row level security is off on a storage table (anon holds every grant on it)"))
    funcs_api = [f for f in funcs if not f["trig"]]
    L["3"] = (per(tables, "tables, views, sequences") + "; "
              + per(funcs_api, "functions (trigger functions are exempt)"))
    for g in grants:
        k = f"{g['s']}.{g['o']}" + (f".{g['col']}" if g["col"] else "") + f"#{g['who']}:{g['priv']}"
        F.append(("3", k, f"{g['who']} has {g['priv']}" + (f" on column {g['col']}" if g["col"] else "")))
    for f in funcs_api:
        if f["public_exec"] or f["anon_acl"]:
            who = "PUBLIC (the Postgres default; revoke it)" if f["public_exec"] else "anon"
            F.append(("3", f"{f['s']}.{f['o']}({f['args']})#{'PUBLIC' if f['public_exec'] else 'anon'}:EXECUTE", f"{who} can EXECUTE"))
    ps = [p for p in pols]
    sss = sorted(set(schemas) | {"storage"})
    L["5"] = per(ps, "policies", sss)
    L["4"] = L["5"] + f"; storage {len(buckets)} public bucket(s)"
    for p in ps:
        k = f"{p['s']}.{p['o']}#{p['name']}"
        if "PUBLIC" in p["roles"] or "anon" in p["roles"]:
            F.append(("4", k, "policy reaches " + ("PUBLIC (no TO clause or TO public)" if "PUBLIC" in p["roles"] else "anon")))
        for part, txt in (("USING", p["qual"]), ("WITH CHECK", p["wcheck"])):
            if txt is not None and re.sub(r"[()\s]", "", txt).lower() == "true":
                F.append(("5", f"{k}:{part}", f"{part} (true)"))
    for b in buckets: F.append(("4", f"storage.buckets#{b['id']}", "the bucket is public (served to anyone without a policy)"))
    defs = [f for f in funcs if f["definer"]]
    L["6"] = per(defs, "SECURITY DEFINER functions")
    for f in defs:
        k = f"{f['s']}.{f['o']}({f['args']})"
        if not any(c.lower().startswith("search_path=") for c in (f["cfg"] or [])):
            F.append(("6", k + "#search_path", "no SET search_path"))
        if not f["trig"] and f["anon_exec"]:
            F.append(("6", k + "#execute", "executable by anon or PUBLIC"))
    if fn_before is not None:
        L["6"] += f"; {len(fn_before)} stand-in functions in auth and storage kept as the stand-in made them"
        for k, b in sorted(fn_before.items()):
            a = (fn_after or {}).get(k)
            if a is None: F.append(("6", k + "#stand-in", "a function the Supabase stand-in provides was dropped"))
            elif a != b:
                what = [n for n in ("def", "owner", "definer", "cfg") if a[n] != b[n]]
                F.append(("6", k + "#stand-in", "a function the Supabase stand-in provides was changed (" + ", ".join({"def": "definition", "owner": "owner", "definer": "SECURITY DEFINER flag", "cfg": "settings"}[w] for w in what) + ")"))
    views = [t for t in tables if t["k"] == "v"]
    L["7"] = per(views, "views")
    for v in views:
        opts = [o.lower().replace(" ", "") for o in (v["ro"] or [])]
        if not any(o in ("security_invoker=true", "security_invoker=on", "security_invoker=1", "security_invoker=yes", "security_invoker=t") for o in opts):
            F.append(("7", key(v), "the view does not use security_invoker (it runs with its owner's rights)"))
    rls_tabs = [t for t in tabs if t["rls"]]
    L["8"] = per(rls_tabs, "RLS tables")
    for t in rls_tabs:
        for cmd, letter, flag in (("INSERT", "a", "w_ins"), ("UPDATE", "w", "w_upd"), ("DELETE", "d", "w_del")):
            if not t[flag]: continue
            ok = any(p["s"] == t["s"] and p["o"] == t["o"] and p["permissive"] and p["cmd"] in ("*", letter)
                     and ("PUBLIC" in p["roles"] or "authenticated" in p["roles"]) for p in pols)
            if not ok: F.append(("8", f"{key(t)}#{cmd}", f"authenticated has {cmd} but no permissive policy covers {cmd} for it (the write is refused silently)"))
    return F, L


def main():
    if len(sys.argv) != 5: stop("usage: access.py <repo-dir> <cfg-json> <postgres-bin-dir> <work-dir>")
    repo, cfg, bindir, work = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3], sys.argv[4]
    known = {}
    for e in cfg.get("known", []): known[(e["rule"], e["object"])] = e["reason"]
    mdir = cfg.get("migrations", "supabase/migrations")
    schemas = cfg.get("schemas")
    src = "checks.access.schemas of the policy"
    if not schemas: stop("checks.access.schemas is required (the exposed schemas; the branch's supabase/config.toml is not read)")
    for s in schemas:
        if not IDENT.match(s): stop(f"schema name {s!r} is not a plain identifier")
    cut = cfg.get("twice_from")
    print(f"C3 database access: schemas {', '.join(schemas)} (from {src}); migrations in {mdir}")
    sys.stdout.reconfigure(line_buffering=True)
    pg = Pg(bindir, work)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    problems9, unknown, shown_known = [], [], []
    t0 = time.time()
    try:
        pg.start()
        r = pg.run([f"{bindir}/postgres", "--version"])
        print(f"postgres: {r.stdout.strip()} (pinned build, started on a unix socket, no TCP); migrations run as role {MIGRATOR}, not a superuser and not CREATEROLE")
        r = pg.psql(SUPERUSER, file=STANDIN)
        if r.returncode: stop(f"the Supabase stand-in does not load: {first_error(r.stderr)}")

        fn_before = stand_in_funcs(pg)
        dirp = os.path.join(repo, mdir)
        names = sorted(os.listdir(dirp)) if os.path.isdir(dirp) else []
        files = [n for n in names if MIGRATION.match(n) and os.path.isfile(os.path.join(dirp, n)) and not os.path.islink(os.path.join(dirp, n))]
        ignored = [n for n in names if n not in files]
        print(f"migrations: {len(files)} files applied in filename order" + (f"; not applied (not NNN_name.sql, as the Supabase CLI): {', '.join(ignored)}" if ignored else ""))
        if not files:
            problems9.append(f"rule 9: no migration found in {mdir} (an empty check passes nothing)")
        applied = 0
        for n in files:
            p = os.path.join(dirp, n)
            rc, err = pg.migrate(p, FILE_TIMEOUT)
            if rc:
                problems9.append(f"rule 9: {mdir}/{n} does not apply (pass 1): {first_error(err)}")
                break
            applied += 1
        print(f"pass 1: {applied} of {len(files)} migrations applied" + ("" if applied == len(files) else " (stopped at the first failure)"))

        if not problems9:
            tables, grants, funcs, pols, buckets, srls = collect(pg, schemas)
            ntab = sum(1 for t in tables if t["k"] in ("r", "p"))
            if ntab == 0: problems9.append(f"rule 9: 0 tables in {', '.join(schemas)} after {len(files)} migrations (nothing to check)")
            findings, looked = judge(schemas, tables, grants, funcs, pols, buckets, srls, fn_before, stand_in_funcs(pg))
            seen = set()
            for rule in sorted(RULES):
                if rule == "9": continue
                fs = [f for f in findings if f[0] == rule]
                print(f"rule {rule} {RULES[rule]}: looked at {looked.get(rule, '')}")
                for _, k, d in fs:
                    seen.add((rule, k))
                    if (rule, k) in known:
                        print(f"  known   {k}: rule {rule}: {d} [{known[(rule, k)]}]"); shown_known.append(k)
                    else:
                        print(f"  FINDING {k}: rule {rule}: {d}"); unknown.append((rule, k))
                if not fs: print("  none")
            for (rule, k), why in sorted(known.items()):
                if (rule, k) not in seen: print(f"note: known case no longer present, remove it from checks.access.known: rule {rule} {k}")

            if cut is not None:
                twice = [n for n in files if n >= cut]
                print(f"apply twice from {cut}: {len(twice)} of {len(files)} migrations are applied a second time; the other {len(files) - len(twice)} are not held to it")
                dschemas = sorted(set(schemas) | {"storage"})
                have = {r["nspname"] for r in pg.query("select nspname from pg_namespace")}
                dschemas = [s for s in dschemas if s in have]
                before = pg.dump(dschemas)
                for n in twice:
                    rc, err = pg.migrate(os.path.join(dirp, n), FILE_TIMEOUT)
                    if rc:
                        problems9.append(f"rule 9: {mdir}/{n} does not apply a second time: {first_error(err)}")
                after = pg.dump(dschemas)
                if before != after:
                    d = [l for l in difflib.unified_diff(before.splitlines(), after.splitlines(), "after pass 1", "after pass 2", lineterm="", n=0)
                         if not l.startswith(("---", "+++", "@@"))]
                    problems9.append(f"rule 9: the second apply changed the schema (pg_dump --schema-only of {', '.join(dschemas)}, {len(d)} lines differ): " + " / ".join(d[:6]))
                elif not any("second time" in p for p in problems9):
                    print(f"pass 2: pg_dump --schema-only of {', '.join(dschemas)} is identical before and after ({len(before.splitlines())} lines)")
            else:
                print("apply twice: off (no checks.access.twice_from in the policy)")
    finally:
        pg.stop()
        shutil.rmtree(work, ignore_errors=True)

    for p in problems9: print(f"  FINDING {p}")
    print(f"({len(unknown)} finding(s), {len(shown_known)} known, {len(problems9)} migration problem(s), {int(time.time() - t0)}s)")
    if unknown or problems9:
        print("FAIL: database access is not as the rules say", file=sys.stderr)
        print("  fix: change the migration (revoke the grant, scope the policy TO authenticated, add the policy or search_path); "
              "a case that must stay goes into checks.access.known on the default branch with a reason", file=sys.stderr)
        return 1
    print(f"PASS: {len(files)} migrations applied, rules 1-9 hold ({len(shown_known)} known cases listed)")
    return 0


sys.exit(main())
