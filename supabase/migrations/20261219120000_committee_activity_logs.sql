-- ============================================================================
-- Migration: 20261219120000_committee_activity_logs.sql
-- Description: Creates the append-only public.committee_activity_logs table
--              for Admin-only Committee Activity Tracking.
--
-- Security & Preservation:
-- - No FK cascade on actor_committee_member_id so audit history survives if
--   a committee account is later removed.
-- - Append-only for service_role (SELECT, INSERT only; no UPDATE or DELETE).
-- - Revoked from public, anon, and authenticated with RLS enabled.
-- - Does NOT alter approvals, staff_existing_head_designation_audit,
--   household_head_transfer_audit, or backup export schemas.
-- ============================================================================

begin;

create table if not exists public.committee_activity_logs (
  id uuid primary key default gen_random_uuid(),
  actor_committee_member_id uuid null,
  actor_user_id uuid not null,
  actor_name text not null,
  actor_role text not null
    constraint committee_activity_logs_actor_role_check
    check (actor_role in ('committee', 'admin')),
  category text not null
    constraint committee_activity_logs_category_check
    check (category in ('household', 'member', 'account', 'export')),
  action text not null,
  summary text not null,
  target_type text null,
  target_id text null,
  target_label text null,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists idx_committee_activity_logs_created_id
  on public.committee_activity_logs (created_at desc, id desc);

create index if not exists idx_committee_activity_logs_actor_created
  on public.committee_activity_logs (actor_user_id, created_at desc);

create index if not exists idx_committee_activity_logs_category_created
  on public.committee_activity_logs (category, created_at desc);

alter table public.committee_activity_logs
  enable row level security;

revoke all on table public.committee_activity_logs
  from public, anon, authenticated, service_role;

grant select, insert on table public.committee_activity_logs
  to service_role;

-- Verification assertions
do $$
begin
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.committee_activity_logs'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Verification failed: RLS is not enabled on public.committee_activity_logs';
  end if;

  if pg_catalog.has_table_privilege('anon', 'public.committee_activity_logs', 'SELECT') or
     pg_catalog.has_table_privilege('authenticated', 'public.committee_activity_logs', 'SELECT') or
     pg_catalog.has_table_privilege('anon', 'public.committee_activity_logs', 'INSERT') or
     pg_catalog.has_table_privilege('authenticated', 'public.committee_activity_logs', 'INSERT') then
    raise exception 'Verification failed: anon or authenticated has unexpected privileges on public.committee_activity_logs';
  end if;

  if not pg_catalog.has_table_privilege('service_role', 'public.committee_activity_logs', 'SELECT') or
     not pg_catalog.has_table_privilege('service_role', 'public.committee_activity_logs', 'INSERT') or
     pg_catalog.has_table_privilege('service_role', 'public.committee_activity_logs', 'UPDATE') or
     pg_catalog.has_table_privilege('service_role', 'public.committee_activity_logs', 'DELETE') then
    raise exception 'Verification failed: service_role must have SELECT and INSERT only on public.committee_activity_logs';
  end if;
end;
$$;

commit;
