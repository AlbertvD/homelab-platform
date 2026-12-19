-- C3 stand-in for Supabase: what C3 (checks/access.sh) ASSUMES Supabase provides. Versioned with the check.
-- Run once, as the cluster's superuser (named supabase_admin, as in Supabase), in an empty database, before any
-- migration. Migrations then run as the role `postgres`, which is NOT a superuser (as on Supabase).
--
-- Every statement says where it comes from. Sources, read 2026-12-19 on the default branch of each repo at:
--   [PG]   github.com/supabase/postgres   133d1efa1a85dca4d7e7f13621b369bb3150c76b  migrations/db/...
--   [ST]   github.com/supabase/storage    bc21f0424367ea741f1f5c9fc464a9af9e4d0643  migrations/tenant/...
--   [AU]   github.com/supabase/auth       2732acc2ae3ded09b71f5964decc631b8a2fe6bb  migrations/...
-- NOT verified against a live Supabase database: the default privileges `for role postgres` below (see the note there).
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
-- [PG] init-scripts/00000000000001-auth-schema.sql and 00000000000002-storage-schema.sql: the service owners
create role supabase_auth_admin noinherit createrole login;
create role supabase_storage_admin noinherit createrole login;
-- [PG] migrations/20220609081115_grant-supabase-auth-admin-and-supabase-storage-admin-to-postgres.sql
-- (and init-scripts/00000000000003-post-setup.sql:4 for the search_path): the role that runs migrations is `postgres`,
-- a member of the two owners, with createrole and createdb and no superuser.
create role postgres login createrole createdb bypassrls;
grant supabase_auth_admin, supabase_storage_admin to postgres;
alter role postgres set search_path to public, extensions;                      -- [PG] 00000000000003-post-setup.sql:4

-- schemas, extensions ------------------------------------------------------------------------------------------
-- [PG] init-scripts/00000000000000-initial-schema.sql: the extensions schema; postgres, anon, authenticated and
-- service_role may use it
create schema extensions;
grant usage on schema extensions to postgres, anon, authenticated, service_role;
-- [PG] migrations/20230224042246_grant_extensions_perms_for_postgres.sql: postgres can create objects there
grant all on schema extensions to postgres with grant option;
alter default privileges in schema extensions grant all on tables to postgres with grant option;
alter default privileges in schema extensions grant all on routines to postgres with grant option;
alter default privileges in schema extensions grant all on sequences to postgres with grant option;
-- [PG] init-scripts/00000000000000-initial-schema.sql installs uuid-ossp and pgcrypto in `extensions`. pgcrypto ships
-- with the build; uuid-ossp is left out (it needs a system library the build may not link): a migration that uses it
-- stops at pass 1 and says so.
create extension pgcrypto with schema extensions;

-- public: usage, and the default privileges every table, function and sequence gets ----------------------------
-- [PG] init-scripts/00000000000000-initial-schema.sql: usage on public, and "alter default privileges in schema public
-- grant all on tables|functions|sequences to postgres, anon, authenticated, service_role" (run there as supabase_admin,
-- repeated with "for user supabase_admin"). The same defaults for objects created by `postgres` (the migration role) are
-- what a Supabase project's pg_default_acl shows: copied here, not read from a live database (UNVERIFIED for live).
grant all on schema public to postgres;
grant usage on schema public to anon, authenticated, service_role;
alter default privileges for role supabase_admin in schema public grant all on tables to postgres, anon, authenticated, service_role;
alter default privileges for role supabase_admin in schema public grant all on functions to postgres, anon, authenticated, service_role;
alter default privileges for role supabase_admin in schema public grant all on sequences to postgres, anon, authenticated, service_role;
alter default privileges for role postgres in schema public grant all on tables to postgres, anon, authenticated, service_role;
alter default privileges for role postgres in schema public grant all on functions to postgres, anon, authenticated, service_role;
alter default privileges for role postgres in schema public grant all on sequences to postgres, anon, authenticated, service_role;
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
-- [PG] init-scripts/00000000000002-storage-schema.sql and [ST] 0001-initialmigration.sql: schema storage; usage and
-- "alter default privileges in schema storage grant all on tables|functions|sequences to postgres, anon, authenticated,
-- service_role" (the effect of that on the storage tables is a table-level ALL for each of the four roles, copied below)
create schema storage authorization supabase_storage_admin;
grant usage on schema storage to postgres, anon, authenticated, service_role;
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
alter table storage.buckets owner to supabase_storage_admin;
alter table storage.objects owner to supabase_storage_admin;
alter table storage.buckets enable row level security;
alter table storage.objects enable row level security;
grant all on storage.buckets, storage.objects to postgres, anon, authenticated, service_role;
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
alter function storage.foldername(text) owner to supabase_storage_admin;
alter function storage.filename(text) owner to supabase_storage_admin;
alter function storage.extension(text) owner to supabase_storage_admin;

-- the migration role owns the database objects it creates in a clean database, and may create in the database
grant create on database postgres to postgres;
