-- C3 stand-in for Supabase: what C3 (checks/access.sh) ASSUMES Supabase provides. Versioned with the check.
-- Run once, as the cluster's superuser (named supabase_admin, as in Supabase), in an empty database, before any
-- migration. Migrations then run as the role `postgres`, which is NOT a superuser (as on Supabase) and, UNLIKE Supabase,
-- NOT CREATEROLE (see "the one deliberate difference" below).
--
-- Every statement says where it comes from. Sources, read 2026-12-19 on the default branch of each repo at:
--   [PG]   github.com/supabase/postgres   133d1efa1a85dca4d7e7f13621b369bb3150c76b  migrations/db/...
--   [ST]   github.com/supabase/storage    bc21f0424367ea741f1f5c9fc464a9af9e4d0643  migrations/tenant/...
--   [AU]   github.com/supabase/auth       2732acc2ae3ded09b71f5964decc631b8a2fe6bb  migrations/...
--   [LIVE] live pg_default_acl, read 2026-12-19 by the director (read-only select on the live Supabase database that serves
--          family-hub, guesthouse-rental and learning-indonesian): the default privileges below.
-- Not provided: pgvector, pg_cron, pg_net, vault, realtime, graphql. A migration that needs them stops at pass 1.
-- Contrib extensions that ship with the Postgres build are allowed (btree_gist, unaccent, pgcrypto, ...).

-- roles --------------------------------------------------------------------------------------------------------
-- [PG] init-scripts/00000000000000-initial-schema.sql: anon, authenticated, service_role, authenticator
create role anon nologin noinherit;
create role authenticated nologin noinherit;
create role service_role nologin noinherit bypassrls;
create role authenticator noinherit login;
grant anon to authenticator;
grant authenticated to authenticator;
grant service_role to authenticator;
-- [PG] init-scripts/00000000000001-auth-schema.sql and 00000000000002-storage-schema.sql: the service owners.
-- THE ONE DELIBERATE DIFFERENCE FROM SUPABASE: these two roles and `postgres` have NO CREATEROLE here (Supabase gives
-- them CREATEROLE). On Postgres 15 a CREATEROLE role can grant itself pg_execute_server_program or pg_read_server_files
-- (directly, or through `set role` to a member role that has CREATEROLE), and then a migration runs shell commands or reads
-- files as the job user (T29 review, point 1). Neither repo's migrations create or alter roles. A migration that does
-- stops at pass 1 with "permission denied to create role"; that is C3 not being able to say, and the fix is in C3.
create role supabase_auth_admin noinherit login;
create role supabase_storage_admin noinherit login;
-- [PG] migrations/db/migrations/10000000000000_demote-postgres.sql: Supabase's postgres is
-- NOSUPERUSER CREATEDB CREATEROLE LOGIN REPLICATION BYPASSRLS; here NOCREATEROLE (above) and no REPLICATION.
-- [PG] migrations/20220609081115_grant-supabase-auth-admin-and-supabase-storage-admin-to-postgres.sql: postgres is a
-- member of the two owners (that file only grants them). init-scripts/00000000000003-post-setup.sql:4: its search_path.
create role postgres login createdb bypassrls;
grant supabase_auth_admin, supabase_storage_admin to postgres;
alter role postgres set search_path to public, extensions;                      -- [PG] 00000000000003-post-setup.sql:4

-- schemas, extensions ------------------------------------------------------------------------------------------
-- [PG] init-scripts/00000000000000-initial-schema.sql: the extensions schema; postgres, anon, authenticated and
-- service_role may use it
create schema extensions;
grant usage on schema extensions to postgres, anon, authenticated, service_role;
-- [PG] migrations/db/migrations/10000000000000_demote-postgres.sql: "grant all on schema extensions to postgres with grant
-- option". (20230224042246 grants on the tables, routines and sequences IN extensions, not on the schema; not reproduced:
-- live has no default privileges on extensions.)
grant all on schema extensions to postgres with grant option;
-- [PG] init-scripts/00000000000000-initial-schema.sql installs uuid-ossp and pgcrypto in `extensions`. pgcrypto ships
-- with the build; uuid-ossp is left out (it needs a system library the build may not link): a migration that uses it
-- stops at pass 1 and says so.
create extension pgcrypto with schema extensions;

-- public: usage, and the default privileges every new table, sequence and function gets ----------------------------
-- [PG] init-scripts/00000000000000-initial-schema.sql: usage on public (and "grant all on schema public to postgres").
-- Default privileges: [LIVE] live pg_default_acl, read 2026-12-19, NOT Supabase's init SQL (which has none for the role
-- that runs migrations): `postgres` in public gives tables anon=r, authenticated=arwd; sequences authenticated=rU (SELECT,
-- USAGE); NO function defaults, so a new function keeps Postgres's own PUBLIC EXECUTE. supabase_admin has none on public,
-- and no schema other than storage (below) has any (guesthouse and the other app schemas: none).
grant all on schema public to postgres;
grant usage on schema public to anon, authenticated, service_role;
alter default privileges for role postgres in schema public grant select on tables to anon;
alter default privileges for role postgres in schema public grant select, insert, update, delete on tables to authenticated;
alter default privileges for role postgres in schema public grant select, usage on sequences to authenticated;
-- Postgres 15 no longer lets PUBLIC create in public; the database is owned by the superuser, as on Supabase.

-- auth ---------------------------------------------------------------------------------------------------------
-- [PG] init-scripts/00000000000001-auth-schema.sql: schema auth, usage for the API roles, auth.users owned by
-- supabase_auth_admin. The columns are the ones migrations read: id, email, raw_user_meta_data (jsonb) plus the
-- usual ones; a migration that needs another column stops at pass 1 and says so.
create schema auth authorization supabase_auth_admin;
grant usage on schema auth to anon, authenticated, service_role, postgres;
create table auth.users (
  instance_id uuid,
  id uuid primary key,
  aud varchar(255),
  role varchar(255),
  email varchar(255),
  encrypted_password varchar(255),
  email_confirmed_at timestamptz,
  raw_app_meta_data jsonb,
  raw_user_meta_data jsonb,
  created_at timestamptz,
  updated_at timestamptz
);
alter table auth.users owner to supabase_auth_admin;
-- [AU] 20211202183645_update_auth_uid.up.sql (uid), and the same pattern for role, email and jwt
create function auth.uid() returns uuid language sql stable as $$
  select nullif(coalesce(current_setting('request.jwt.claim.sub', true),
                         (current_setting('request.jwt.claims', true)::jsonb ->> 'sub')), '')::uuid $$;
create function auth.role() returns text language sql stable as $$
  select nullif(coalesce(current_setting('request.jwt.claim.role', true),
                         (current_setting('request.jwt.claims', true)::jsonb ->> 'role')), '')::text $$;
create function auth.email() returns text language sql stable as $$
  select nullif(coalesce(current_setting('request.jwt.claim.email', true),
                         (current_setting('request.jwt.claims', true)::jsonb ->> 'email')), '')::text $$;
create function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claim', true), ''),
                  nullif(current_setting('request.jwt.claims', true), ''))::jsonb $$;
alter function auth.uid() owner to supabase_auth_admin;
alter function auth.role() owner to supabase_auth_admin;
alter function auth.email() owner to supabase_auth_admin;
alter function auth.jwt() owner to supabase_auth_admin;
-- Supabase leaves these functions executable by PUBLIC (Postgres default), which the API roles use inside policies.

-- storage ------------------------------------------------------------------------------------------------------
-- [PG] init-scripts/00000000000002-storage-schema.sql: schema storage owned by supabase_storage_admin; usage for the four
-- roles. Default privileges: [LIVE] live pg_default_acl, read 2026-12-19: `supabase_storage_admin` in storage gives tables
-- anon=arwd, authenticated=arwd, service_role=arwdDxt, postgres=arwdDxt; sequences rwU (SELECT, UPDATE, USAGE) to those four;
-- functions X (EXECUTE) to those four. The storage objects below are created AS supabase_storage_admin so these defaults
-- apply to them exactly as they do live.
create schema storage authorization supabase_storage_admin;
grant usage on schema storage to postgres, anon, authenticated, service_role;
alter default privileges for role supabase_storage_admin in schema storage grant select, insert, update, delete on tables to anon, authenticated;
alter default privileges for role supabase_storage_admin in schema storage grant all on tables to service_role, postgres;
alter default privileges for role supabase_storage_admin in schema storage grant select, update, usage on sequences to anon, authenticated, service_role, postgres;
alter default privileges for role supabase_storage_admin in schema storage grant execute on functions to anon, authenticated, service_role, postgres;
set role supabase_storage_admin;
-- [ST] 0002-storage-schema.sql (buckets, objects, RLS on objects), 0007-add-rls-to-buckets.sql (RLS on buckets; never
-- forced). The later columns buckets.public, file_size_limit, allowed_mime_types and objects.path_tokens come from
-- later storage migrations (not individually cited here); the stand-in has them because migrations and policies read them.
create table storage.buckets (
  id text primary key,
  name text not null,
  owner uuid,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  public boolean default false,
  file_size_limit bigint,
  allowed_mime_types text[]
);
create unique index bname on storage.buckets (name);
create table storage.objects (
  id uuid not null default gen_random_uuid() primary key,
  bucket_id text references storage.buckets (id),
  name text,
  owner uuid,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  last_accessed_at timestamptz default now(),
  metadata jsonb,
  path_tokens text[]
);
alter table storage.buckets enable row level security;
alter table storage.objects enable row level security;
-- [ST] 0002-storage-schema.sql: the helpers policies call
create function storage.foldername(name text) returns text[] language plpgsql as $$
declare _parts text[];
begin select string_to_array(name, '/') into _parts; return _parts[1:array_length(_parts, 1) - 1]; end $$;
create function storage.filename(name text) returns text language plpgsql as $$
declare _parts text[];
begin select string_to_array(name, '/') into _parts; return _parts[array_length(_parts, 1)]; end $$;
create function storage.extension(name text) returns text language plpgsql as $$
declare _parts text[]; _filename text;
begin select string_to_array(name, '/') into _parts; select _parts[array_length(_parts, 1)] into _filename;
  return reverse(split_part(reverse(_filename), '.', 1)); end $$;
reset role;

-- the migration role owns the database objects it creates in a clean database, and may create in the database
grant create on database postgres to postgres;
