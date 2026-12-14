-- ============================================================================
-- Migration: 20261215120000_add_password_recovery_system.sql
-- Description: Adds locked-down backend storage for Household Password Recovery:
--   1. public.household_security_questions (salted PBKDF2 hashes of 2 fixed
--      security question answers + failed attempt lockout tracking)
--   2. public.password_reset_requests (committee-assisted 6-digit recovery code
--      workflow with partial unique active request constraint per household)
--   3. public.password_recovery_rate_limits (lookup brute-force lockout table)
--
-- Security:
--   - RLS enabled on all three tables with NO policies for anon/authenticated.
--   - All privileges revoked from PUBLIC, anon, authenticated.
--   - DML granted exclusively to service_role (without truncate/references/trigger).
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- ============================================================================
-- 1. public.household_security_questions
-- ============================================================================
create table if not exists public.household_security_questions (
  user_id uuid primary key references auth.users (id) on delete cascade,
  house_id uuid not null unique references public.houses (id) on delete cascade,
  answer_1_hash text not null,
  answer_2_hash text not null,
  salt text not null,
  failed_attempts integer not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint household_security_questions_hashes_check
    check (
      pg_catalog.char_length(pg_catalog.btrim(answer_1_hash)) >= 32
      and pg_catalog.char_length(pg_catalog.btrim(answer_2_hash)) >= 32
      and pg_catalog.char_length(pg_catalog.btrim(salt)) >= 16
    ),
  constraint household_security_questions_failed_attempts_check
    check (failed_attempts >= 0)
);

alter table public.household_security_questions enable row level security;

revoke all on table public.household_security_questions
  from public, anon, authenticated;
grant select, insert, update, delete on table public.household_security_questions
  to service_role;
revoke truncate, references, trigger on table public.household_security_questions
  from service_role;

-- ============================================================================
-- 2. public.password_reset_requests
-- ============================================================================
create table if not exists public.password_reset_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  house_id uuid not null references public.houses (id) on delete cascade,
  status text not null default 'pending',
  code_hash text,
  code_salt text,
  code_expires_at timestamptz,
  code_attempts integer not null default 0,
  issued_by uuid references auth.users (id) on delete set null,
  issued_at timestamptz,
  completed_at timestamptz,
  cancelled_by uuid references auth.users (id) on delete set null,
  cancelled_at timestamptz,
  requested_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint password_reset_requests_status_check
    check (status in ('pending', 'code_issued', 'completed', 'cancelled', 'expired')),
  constraint password_reset_requests_code_attempts_check
    check (code_attempts >= 0),
  constraint password_reset_requests_code_issued_fields_check
    check (
      status <> 'code_issued'
      or (
        code_hash is not null
        and code_salt is not null
        and code_expires_at is not null
      )
    )
);

create unique index if not exists idx_password_reset_requests_one_active_per_house
  on public.password_reset_requests (house_id)
  where status in ('pending', 'code_issued');

create index if not exists idx_password_reset_requests_status_requested
  on public.password_reset_requests (status, requested_at desc);

create index if not exists idx_password_reset_requests_house_id
  on public.password_reset_requests (house_id, requested_at desc);

alter table public.password_reset_requests enable row level security;

revoke all on table public.password_reset_requests
  from public, anon, authenticated;
grant select, insert, update, delete on table public.password_reset_requests
  to service_role;
revoke truncate, references, trigger on table public.password_reset_requests
  from service_role;

-- ============================================================================
-- 3. public.password_recovery_rate_limits
-- ============================================================================
create table if not exists public.password_recovery_rate_limits (
  lookup_key text primary key,
  failed_attempts integer not null default 0,
  window_started_at timestamptz not null default now(),
  locked_until timestamptz,
  constraint password_recovery_rate_limits_attempts_check
    check (failed_attempts >= 0)
);

alter table public.password_recovery_rate_limits enable row level security;

revoke all on table public.password_recovery_rate_limits
  from public, anon, authenticated;
grant select, insert, update, delete on table public.password_recovery_rate_limits
  to service_role;
revoke truncate, references, trigger on table public.password_recovery_rate_limits
  from service_role;

-- ============================================================================
-- 4. Postcondition Assertions
-- ============================================================================
do $$
declare
  v_table text;
  v_rls boolean;
  v_priv text;
begin
  foreach v_table in array array[
    'public.household_security_questions',
    'public.password_reset_requests',
    'public.password_recovery_rate_limits'
  ]
  loop
    select c.relrowsecurity
      into v_rls
      from pg_catalog.pg_class as c
     where c.oid = to_regclass(v_table);

    if coalesce(v_rls, false) is not true then
      raise exception 'Security assertion failed: RLS is not enabled on %', v_table;
    end if;

    foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE']
    loop
      if has_table_privilege('anon', v_table, v_priv) or
         has_table_privilege('authenticated', v_table, v_priv) then
        raise exception 'Security assertion failed: anon/authenticated has % privilege on %', v_priv, v_table;
      end if;

      if not has_table_privilege('service_role', v_table, v_priv) then
        raise exception 'Security assertion failed: service_role lacks % privilege on %', v_priv, v_table;
      end if;
    end loop;

    if has_table_privilege('service_role', v_table, 'TRUNCATE') then
      raise exception 'Security assertion failed: service_role has excessive TRUNCATE privilege on %', v_table;
    end if;
  end loop;

  if to_regclass('public.idx_password_reset_requests_one_active_per_house') is null then
    raise exception 'Missing partial unique index idx_password_reset_requests_one_active_per_house';
  end if;
end $$;

commit;
