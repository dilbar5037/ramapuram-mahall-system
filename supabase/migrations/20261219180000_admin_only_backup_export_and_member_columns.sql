-- ============================================================================
-- Migration: 20261219180000_admin_only_backup_export_and_member_columns.sql
-- Description: Tightens create_backup_export_snapshot to active Admin-only
--              access and aligns snapshot columns with the active schema
--              (removes legacy ration_card_no / has_serious_illness /
--              is_committee_managed; adds expected_member_count on
--              house_details and the 5 missing active columns on members).
-- ============================================================================

begin;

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

  if not (found and coalesce(v_caller.is_active, false) is true and v_caller.role = 'admin') then
    raise exception 'Forbidden: active admin membership required for backup export'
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
          'house_type', hd.house_type,
          'ration_card_type', hd.ration_card_type,
          'created_at', hd.created_at,
          'expected_member_count', hd.expected_member_count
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
          'has_disability_over_40_percent', m.has_disability_over_40_percent,
          'has_other_health_condition', m.has_other_health_condition,
          'other_health_condition_details', m.other_health_condition_details,
          'is_orphan_under_18', m.is_orphan_under_18,
          'blood_group', m.blood_group,
          'interested_in_blood_donation', m.interested_in_blood_donation,
          'remarks', m.remarks,
          'created_at', m.created_at,
          'unmarried_after_30', m.unmarried_after_30,
          'education_details', m.education_details,
          'education_status', m.education_status,
          'occupation_details', m.occupation_details,
          'wants_competitive_exam_training', m.wants_competitive_exam_training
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

do $$
declare
  v_fn_src text;
begin
  -- Assertion 1: RPC execute restricted exclusively to service_role
  if has_function_privilege('public', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('anon', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') then
    raise exception 'Migration assertion failed: create_backup_export_snapshot execute privileges incorrect';
  end if;

  -- Assertion 2: RPC source enforces Admin-only, excludes secrets/removed fields
  select p.prosrc
    into v_fn_src
    from pg_catalog.pg_proc as p
   where p.oid = 'public.create_backup_export_snapshot(uuid, integer)'::regprocedure;

  if v_fn_src ~* '\yh\.pin\y' or v_fn_src ~* '\yauth\.users\y' then
    raise exception 'Migration assertion failed: sensitive field or table reference detected in snapshot RPC';
  end if;
  if v_fn_src ~* '\yration_card_no\y' or v_fn_src ~* '\yhas_serious_illness\y' then
    raise exception 'Migration assertion failed: removed legacy column detected in snapshot RPC';
  end if;
  if v_fn_src !~* 'v_caller\.role\s*=\s*''admin''' then
    raise exception 'Migration assertion failed: Admin-only role check missing in snapshot RPC';
  end if;
end $$;

commit;
