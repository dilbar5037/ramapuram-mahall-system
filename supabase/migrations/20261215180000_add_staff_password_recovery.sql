-- ============================================================================
-- Migration: 20261215180000_add_staff_password_recovery.sql
-- Description: Adds locked-down backend storage for Staff (non-Admin Committee)
--   Password Recovery:
--   1. public.staff_password_reset_requests (admin-issued 6-digit recovery code
--      workflow with partial unique active request constraint per user_id)
--
-- Security:
--   - RLS enabled with NO policies for anon/authenticated.
--   - All privileges revoked from PUBLIC, anon, authenticated.
--   - DML granted exclusively to service_role (without truncate/references/trigger).
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- ============================================================================
-- 1. public.staff_password_reset_requests
-- ============================================================================
create table if not exists public.staff_password_reset_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  committee_member_id uuid not null references public.committee_members (id) on delete cascade,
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
  constraint staff_password_reset_requests_status_check
    check (status in ('pending', 'code_issued', 'completed', 'cancelled', 'expired')),
  constraint staff_password_reset_requests_code_attempts_check
    check (code_attempts >= 0),
  constraint staff_password_reset_requests_code_issued_fields_check
    check (
      status <> 'code_issued'
      or (
        code_hash is not null
        and code_salt is not null
        and code_expires_at is not null
      )
    )
);

create unique index if not exists idx_staff_password_reset_requests_one_active_per_user
  on public.staff_password_reset_requests (user_id)
  where status in ('pending', 'code_issued');

create index if not exists idx_staff_password_reset_requests_status_requested
  on public.staff_password_reset_requests (status, requested_at desc);

create index if not exists idx_staff_password_reset_requests_committee_member_id
  on public.staff_password_reset_requests (committee_member_id, requested_at desc);

alter table public.staff_password_reset_requests enable row level security;

revoke all on table public.staff_password_reset_requests
  from public, anon, authenticated;
grant select, insert, update, delete on table public.staff_password_reset_requests
  to service_role;
revoke truncate, references, trigger on table public.staff_password_reset_requests
  from service_role;

-- ============================================================================
-- 2. Postcondition Assertions
-- ============================================================================
do $$
declare
  v_rls boolean;
  v_priv text;
begin
  select c.relrowsecurity
    into v_rls
    from pg_catalog.pg_class as c
   where c.oid = to_regclass('public.staff_password_reset_requests');

  if coalesce(v_rls, false) is not true then
    raise exception 'Security assertion failed: RLS is not enabled on public.staff_password_reset_requests';
  end if;

  foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE']
  loop
    if has_table_privilege('anon', 'public.staff_password_reset_requests', v_priv) or
       has_table_privilege('authenticated', 'public.staff_password_reset_requests', v_priv) then
      raise exception 'Security assertion failed: anon/authenticated has % privilege on public.staff_password_reset_requests', v_priv;
    end if;

    if not has_table_privilege('service_role', 'public.staff_password_reset_requests', v_priv) then
      raise exception 'Security assertion failed: service_role lacks % privilege on public.staff_password_reset_requests', v_priv;
    end if;
  end loop;

  if has_table_privilege('service_role', 'public.staff_password_reset_requests', 'TRUNCATE') then
    raise exception 'Security assertion failed: service_role has excessive TRUNCATE privilege on public.staff_password_reset_requests';
  end if;

  if to_regclass('public.idx_staff_password_reset_requests_one_active_per_user') is null then
    raise exception 'Missing partial unique index idx_staff_password_reset_requests_one_active_per_user';
  end if;
end $$;

commit;
