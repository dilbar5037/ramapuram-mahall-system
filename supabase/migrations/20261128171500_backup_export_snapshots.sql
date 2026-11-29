-- ============================================================================
-- Migration: 20261128171500_backup_export_snapshots.sql
-- Description: Creates protected, short-lived, service-role-only backup
--              snapshot tables and an atomic single-statement PostgreSQL
--              snapshot RPC (create_backup_export_snapshot) for Admin and
--              Committee full-backup exports.
--
-- Security & Consistency:
-- - Both snapshot tables enable RLS with NO anon/authenticated policies and
--   revoke all direct access from public, anon, and authenticated.
-- - create_backup_export_snapshot is SECURITY DEFINER, executable ONLY by
--   service_role, and independently verifies active Admin or Committee role.
-- - Reads all five allowlisted tables in ONE SQL statement (CTE) so every
--   foreign-key relationship and count shares one consistent PostgreSQL
--   statement snapshot.
-- - Explicitly omits houses.pin, auth.users, credentials, and tokens.
-- - Expires temporary snapshots after 30 minutes (default) and cleans up
--   expired snapshots on subsequent export runs.
-- ============================================================================

begin;

-- 1. Protected backup export job tracking table
create table if not exists public.backup_export_jobs (
  id uuid primary key default gen_random_uuid(),
  requested_by_user_id uuid not null references auth.users (id) on delete cascade,
  requested_by_committee_id uuid null references public.committee_members (id) on delete set null,
  requested_by_role text not null check (requested_by_role in ('admin', 'committee')),
  status text not null default 'active' check (status in ('active', 'completed', 'aborted')),
  snapshot_at timestamptz not null default pg_catalog.now(),
  expires_at timestamptz not null,
  completed_at timestamptz null,
  aborted_at timestamptz null,
  expected_counts jsonb not null default '{}'::jsonb
);

create index if not exists idx_backup_export_jobs_owner_status
  on public.backup_export_jobs (requested_by_user_id, status, expires_at);

create index if not exists idx_backup_export_jobs_expires_at
  on public.backup_export_jobs (expires_at);

-- 2. Protected snapshot rows table (cascades cleanly when job is deleted)
create table if not exists public.backup_export_snapshot_rows (
  job_id uuid not null references public.backup_export_jobs (id) on delete cascade,
  table_name text not null check (
    table_name in ('houses', 'house_details', 'members', 'household_users', 'approvals')
  ),
  seq bigint not null,
  row_id uuid not null,
  row_data jsonb not null,
  primary key (job_id, table_name, seq),
  constraint backup_export_snapshot_rows_unique_row_id unique (job_id, table_name, row_id)
);

-- 3. Lock down both tables (service_role only, zero client/resident exposure)
alter table public.backup_export_jobs enable row level security;
alter table public.backup_export_snapshot_rows enable row level security;

revoke all on table public.backup_export_jobs from public, anon, authenticated;
revoke all on table public.backup_export_snapshot_rows from public, anon, authenticated;

grant select, insert, update, delete on table public.backup_export_jobs to service_role;
grant select, insert, update, delete on table public.backup_export_snapshot_rows to service_role;

revoke truncate, references, trigger on table public.backup_export_jobs from service_role;
revoke truncate, references, trigger on table public.backup_export_snapshot_rows from service_role;

-- 4. Atomic single-statement PostgreSQL snapshot RPC
create or replace function public.create_backup_export_snapshot(
  p_requesting_user_id uuid,
  p_ttl_minutes integer default 30
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller record;
  v_ttl_minutes integer;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_job_id uuid;
  v_cnt_houses bigint := 0;
  v_cnt_house_details bigint := 0;
  v_cnt_members bigint := 0;
  v_cnt_household_users bigint := 0;
  v_cnt_approvals bigint := 0;
  v_expected_counts jsonb;
begin
  if p_requesting_user_id is null then
    raise exception 'Requesting user ID is required'
      using errcode = '22023';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_caller
    from public.committee_members as cm
   where cm.user_id = p_requesting_user_id
   limit 1;

  if not found or coalesce(v_caller.is_active, false) is false or
     v_caller.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active admin or committee membership required for backup export'
      using errcode = '42501';
  end if;

  v_ttl_minutes := greatest(5, least(coalesce(p_ttl_minutes, 30), 60));
  v_now := pg_catalog.clock_timestamp();
  v_expires_at := v_now + pg_catalog.make_interval(mins => v_ttl_minutes);

  -- Clean up any abandoned or expired snapshots first
  delete from public.backup_export_jobs
   where expires_at <= v_now
      or status in ('completed', 'aborted');

  insert into public.backup_export_jobs (
    requested_by_user_id,
    requested_by_committee_id,
    requested_by_role,
    status,
    snapshot_at,
    expires_at,
    expected_counts
  )
  values (
    p_requesting_user_id,
    v_caller.id,
    v_caller.role,
    'active',
    v_now,
    v_expires_at,
    '{}'::jsonb
  )
  returning id into v_job_id;

  -- Single SQL statement reading all five source tables under one MVCC statement snapshot
  with
    src_houses as (
      select
        pg_catalog.row_number() over (order by h.created_at asc nulls last, h.id asc) as seq,
        h.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', h.id,
          'mahall_house_number', h.mahall_house_number,
          'phone_number', h.phone_number,
          'is_approved', h.is_approved,
          'status', h.status,
          'is_committee_managed', h.is_committee_managed,
          'claimed_at', h.claimed_at,
          'mahall_ward_number', h.mahall_ward_number,
          'locality', h.locality,
          'created_at', h.created_at
        ) as row_data
      from public.houses as h
    ),
    src_house_details as (
      select
        pg_catalog.row_number() over (order by hd.created_at asc nulls last, hd.id asc) as seq,
        hd.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', hd.id,
          'house_id', hd.house_id,
          'mahall_house_number', hd.mahall_house_number,
          'head_name', hd.head_name,
          'father_name', hd.father_name,
          'father_alive', hd.father_alive,
          'house_name', hd.house_name,
          'mahall_ward_number', hd.mahall_ward_number,
          'locality', hd.locality,
          'phone_number', hd.phone_number,
          'whatsapp_number', hd.whatsapp_number,
          'ration_card_no', hd.ration_card_no,
          'house_type', hd.house_type,
          'ration_card_type', hd.ration_card_type,
          'created_at', hd.created_at
        ) as row_data
      from public.house_details as hd
    ),
    src_members as (
      select
        pg_catalog.row_number() over (order by m.created_at asc nulls last, m.id asc) as seq,
        m.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', m.id,
          'house_id', m.house_id,
          'full_name', m.full_name,
          'gender', m.gender,
          'date_of_birth', m.date_of_birth,
          'age', m.age,
          'relation', m.relation,
          'marital_status', m.marital_status,
          'education', m.education,
          'occupation', m.occupation,
          'madrasa_education', m.madrasa_education,
          'disease', m.disease,
          'is_bedridden', m.is_bedridden,
          'has_cancer', m.has_cancer,
          'has_kidney_disease', m.has_kidney_disease,
          'has_serious_illness', m.has_serious_illness,
          'has_disability_over_40_percent', m.has_disability_over_40_percent,
          'has_other_health_condition', m.has_other_health_condition,
          'other_health_condition_details', m.other_health_condition_details,
          'is_orphan_under_18', m.is_orphan_under_18,
          'blood_group', m.blood_group,
          'interested_in_blood_donation', m.interested_in_blood_donation,
          'remarks', m.remarks,
          'created_at', m.created_at
        ) as row_data
      from public.members as m
    ),
    src_household_users as (
      select
        pg_catalog.row_number() over (order by hu.created_at asc nulls last, hu.id asc) as seq,
        hu.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', hu.id,
          'user_id', hu.user_id,
          'house_id', hu.house_id,
          'created_at', hu.created_at
        ) as row_data
      from public.household_users as hu
    ),
    src_approvals as (
      select
        pg_catalog.row_number() over (order by a.created_at asc nulls last, a.id asc) as seq,
        a.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', a.id,
          'house_id', a.house_id,
          'approved_by', a.approved_by,
          'approver_name', a.approver_name,
          'approver_role', a.approver_role,
          'status', a.status,
          'remark', a.remark,
          'created_at', a.created_at
        ) as row_data
      from public.approvals as a
    ),
    all_snapshot_rows as (
      select 'houses'::text as table_name, seq, row_id, row_data from src_houses
      union all
      select 'house_details'::text as table_name, seq, row_id, row_data from src_house_details
      union all
      select 'members'::text as table_name, seq, row_id, row_data from src_members
      union all
      select 'household_users'::text as table_name, seq, row_id, row_data from src_household_users
      union all
      select 'approvals'::text as table_name, seq, row_id, row_data from src_approvals
    ),
    inserted_snapshot_rows as (
      insert into public.backup_export_snapshot_rows (
        job_id,
        table_name,
        seq,
        row_id,
        row_data
      )
      select
        v_job_id,
        table_name,
        seq,
        row_id,
        row_data
      from all_snapshot_rows
      returning table_name
    )
  select
    count(*) filter (where table_name = 'houses')::bigint,
    count(*) filter (where table_name = 'house_details')::bigint,
    count(*) filter (where table_name = 'members')::bigint,
    count(*) filter (where table_name = 'household_users')::bigint,
    count(*) filter (where table_name = 'approvals')::bigint
  into
    v_cnt_houses,
    v_cnt_house_details,
    v_cnt_members,
    v_cnt_household_users,
    v_cnt_approvals
  from inserted_snapshot_rows;

  v_expected_counts := pg_catalog.jsonb_build_object(
    'houses', coalesce(v_cnt_houses, 0),
    'house_details', coalesce(v_cnt_house_details, 0),
    'members', coalesce(v_cnt_members, 0),
    'household_users', coalesce(v_cnt_household_users, 0),
    'approvals', coalesce(v_cnt_approvals, 0)
  );

  update public.backup_export_jobs
     set expected_counts = v_expected_counts
   where id = v_job_id;

  return pg_catalog.jsonb_build_object(
    'job_id', v_job_id,
    'requested_by_user_id', p_requesting_user_id,
    'requested_by_role', v_caller.role,
    'snapshot_at', v_now,
    'expires_at', v_expires_at,
    'expected_counts', v_expected_counts
  );
end;
$$;

revoke all on function public.create_backup_export_snapshot(uuid, integer)
  from public, anon, authenticated;
grant execute on function public.create_backup_export_snapshot(uuid, integer)
  to service_role;

-- 5. Verification Assertions
do $$
declare
  v_table text;
  v_fn_src text;
begin
  -- Assertion 1: Both snapshot tables exist with RLS enabled and zero client privileges
  foreach v_table in array array[
    'public.backup_export_jobs',
    'public.backup_export_snapshot_rows'
  ] loop
    if not exists (
      select 1
        from pg_catalog.pg_class
       where oid = v_table::regclass
         and relrowsecurity = true
    ) then
      raise exception 'Migration assertion failed: RLS not enabled on %', v_table;
    end if;

    if has_table_privilege('anon', v_table, 'SELECT') or
       has_table_privilege('anon', v_table, 'INSERT') or
       has_table_privilege('anon', v_table, 'UPDATE') or
       has_table_privilege('anon', v_table, 'DELETE') or
       has_table_privilege('authenticated', v_table, 'SELECT') or
       has_table_privilege('authenticated', v_table, 'INSERT') or
       has_table_privilege('authenticated', v_table, 'UPDATE') or
       has_table_privilege('authenticated', v_table, 'DELETE') then
      raise exception 'Migration assertion failed: client roles have privileges on %', v_table;
    end if;

    if not has_table_privilege('service_role', v_table, 'SELECT') or
       not has_table_privilege('service_role', v_table, 'INSERT') or
       not has_table_privilege('service_role', v_table, 'UPDATE') or
       not has_table_privilege('service_role', v_table, 'DELETE') then
      raise exception 'Migration assertion failed: service_role lacks DML privileges on %', v_table;
    end if;
  end loop;

  -- Assertion 2: RPC execute restricted exclusively to service_role
  if has_function_privilege('anon', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') then
    raise exception 'Migration assertion failed: create_backup_export_snapshot execute privileges incorrect';
  end if;

  -- Assertion 3: RPC source never extracts sensitive secrets/PIN/auth tables
  select p.prosrc
    into v_fn_src
    from pg_catalog.pg_proc as p
   where p.oid = 'public.create_backup_export_snapshot(uuid, integer)'::regprocedure;

  if v_fn_src ~* '\bh\.pin\b' or v_fn_src ~* '\bauth\.users\b' then
    raise exception 'Migration assertion failed: sensitive field or table reference detected in snapshot RPC';
  end if;
end $$;

commit;
