-- ============================================================================
-- Migration: 20261201143000_auto_household_completion.sql
-- Description: Implements automatic household completion and status transition
--              (unclaimed -> draft -> pending -> approved) in a single atomic
--              database transaction across all write paths.
--
-- Changes:
-- 1. Adds nullable integer column public.house_details.expected_member_count
--    with CHECK (expected_member_count is null or expected_member_count >= 1).
--    Preserves NULL on all existing rows (never backfilled or guessed).
-- 2. Updates public.create_backup_export_snapshot(uuid, integer) to include
--    expected_member_count in exported house_details snapshots.
-- 3. Adds internal lock-ordered mutation and completeness evaluation helpers:
--      771903 per-user lock -> 2102 canonical-house lock -> houses row
--      -> house_details / members rows
-- 4. Provides transactional SECURITY DEFINER RPCs for all write paths:
--    - public.autosave_house_details(uuid, bigint, jsonb)         [authenticated]
--    - public.autosave_member(uuid, uuid, boolean, bigint, jsonb)  [authenticated]
--    - public.delete_member_safely(uuid, uuid, bigint)             [authenticated]
--    - public.submit_household_for_approval(uuid)                  [authenticated, service_role]
--    - public.get_household_completion_status(uuid)                [authenticated]
--    - public.staff_save_house_details(uuid, uuid, bigint, jsonb)  [service_role]
--    - public.staff_submit_household(uuid, uuid)                   [service_role]
--    - public.staff_get_household_completeness(uuid)               [service_role]
-- 5. Hardens client table permissions so authenticated residents mutate ONLY
--    via locked transactional RPCs while preserving SELECT + all RLS policies.
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- Acquire table locks in consistent parent-to-child order before DDL
lock table public.houses in access exclusive mode;
lock table public.house_details in access exclusive mode;
lock table public.members in access exclusive mode;

-- ============================================================================
-- 1. Preflight Verification
-- ============================================================================
do $$
declare
  v_houses_count bigint;
  v_details_count bigint;
  v_members_count bigint;
begin
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.houses'::regclass
       and relrowsecurity = true
  ) or not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.house_details'::regclass
       and relrowsecurity = true
  ) or not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.members'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Preflight failed: core household tables missing or RLS disabled';
  end if;

  if exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.house_details'::regclass
       and a.attname = 'ration_card_no'
       and a.attnum > 0
       and not a.attisdropped
  ) then
    raise exception 'Preflight failed: ration_card_no must already be removed';
  end if;

  if exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.houses'::regclass
       and a.attname = 'is_committee_managed'
       and a.attnum > 0
       and not a.attisdropped
  ) then
    raise exception 'Preflight failed: is_committee_managed must already be removed';
  end if;

  select count(*) into v_houses_count from public.houses;
  select count(*) into v_details_count from public.house_details;
  select count(*) into v_members_count from public.members;

  perform pg_catalog.set_config('mahall_auto.pre_houses_count', v_houses_count::text, true);
  perform pg_catalog.set_config('mahall_auto.pre_details_count', v_details_count::text, true);
  perform pg_catalog.set_config('mahall_auto.pre_members_count', v_members_count::text, true);
end $$;

-- ============================================================================
-- 2. Add public.house_details.expected_member_count (Nullable, Minimum 1)
--    Existing rows retain NULL; never backfilled from current member rows.
-- ============================================================================
alter table public.house_details
  add column if not exists expected_member_count integer null;

alter table public.house_details
  drop constraint if exists house_details_expected_member_count_positive,
  add constraint house_details_expected_member_count_positive
  check (expected_member_count is null or expected_member_count >= 1);

-- ============================================================================
-- 3. Update public.create_backup_export_snapshot(uuid, integer)
--    Adds expected_member_count to exported house_details snapshot rows.
-- ============================================================================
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

-- ============================================================================
-- 4. Shared Internal Validation, Locking, and Completeness Helpers
--    (Executed internally by SECURITY DEFINER RPCs only; direct execution revoked.)
-- ============================================================================
create or replace function public.normalize_indian_mobile(p_raw text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_trimmed text;
  v_digits text;
begin
  if p_raw is null then
    return null;
  end if;
  v_trimmed := pg_catalog.btrim(p_raw);
  if v_trimmed = '' then
    return null;
  end if;
  if v_trimmed ~ '[^0-9[:space:]+()-]' then
    return null;
  end if;
  v_digits := pg_catalog.regexp_replace(v_trimmed, '[^0-9]', '', 'g');
  if pg_catalog.length(v_digits) = 11 and v_digits like '0%' then
    v_digits := pg_catalog.substr(v_digits, 2);
  elsif pg_catalog.length(v_digits) = 12 and v_digits like '91%' then
    v_digits := pg_catalog.substr(v_digits, 3);
  elsif pg_catalog.length(v_digits) = 13 and v_digits like '091%' then
    v_digits := pg_catalog.substr(v_digits, 4);
  elsif pg_catalog.length(v_digits) <> 10 then
    return null;
  end if;
  if v_digits ~ '^[6-9][0-9]{9}$' then
    return v_digits;
  end if;
  return null;
end;
$$;

revoke all on function public.normalize_indian_mobile(text)
  from public, anon, authenticated, service_role;

create or replace function public.is_valid_mahall_ward_locality(
  p_ward text,
  p_locality text
)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select exists (
    select 1
      from (
        values
          ('1', 'Naranath'),
          ('1', 'Melechola'),
          ('1', 'Blockpadi'),
          ('1', 'Pallipadi'),
          ('1', 'Konimukk'),
          ('1', 'Schoolpadi'),
          ('1', 'Kallaramkunnu'),
          ('1', 'Avathkattil Kulambu'),
          ('1', 'Mele Kalavu'),
          ('2', 'Konganpara'),
          ('2', 'Manakkalthodi'),
          ('2', 'Avathkattil'),
          ('2', 'Valiyakulam'),
          ('2', 'Pee paadam'),
          ('2', 'Nellisheri Mukk'),
          ('2', 'Kalakkapara Mukk'),
          ('2', 'Erikkinkode'),
          ('2', 'Mollakka School'),
          ('2', 'Veluthedath Mukk'),
          ('3', 'Thayyil Mukk'),
          ('3', 'Thekkepuram'),
          ('3', 'Poolenkunnan Kulambu'),
          ('3', 'Rahath Nagar'),
          ('3', 'Schoolpadi'),
          ('3', 'Mambatta kunnu'),
          ('3', 'Kallayi mukk'),
          ('4', 'Punarppa'),
          ('4', 'Naranath'),
          ('4', 'porunnunparambu'),
          ('4', 'Blockpadi'),
          ('4', 'palliayal'),
          ('4', 'Thottathodi Kadavu'),
          ('4', 'Kallayi mukk'),
          ('4', 'pallipadi'),
          ('4', 'Kodumbally')
      ) as auth_map(ward, locality)
     where auth_map.ward = p_ward
       and auth_map.locality = p_locality
  );
$$;

revoke all on function public.is_valid_mahall_ward_locality(text, text)
  from public, anon, authenticated, service_role;

-- Enforces strict global lock order compatible with release_household_claim & archive_house_safely:
--   771903 per-user lock -> 2102 canonical-house lock -> houses row -> house_details/member rows
create or replace function public.acquire_household_mutation_locks(
  p_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_initial_house_number text;
  v_clean_house_number text;
  v_house_lock bigint;
  v_initial_user_id uuid;
  v_user_id uuid;
  v_house record;
begin
  if p_house_id is null then
    raise exception 'Missing house_id'
      using errcode = '22023';
  end if;

  -- 1. Unlocked pre-lookup for deterministic advisory lock keys
  select h.mahall_house_number
    into v_initial_house_number
    from public.houses as h
   where h.id = p_house_id;

  if not found then
    raise exception 'Household not found: %', p_house_id
      using errcode = 'P0002';
  end if;

  v_clean_house_number := upper(pg_catalog.btrim(coalesce(v_initial_house_number, '')));

  select hu.user_id
    into v_initial_user_id
    from public.household_users as hu
   where hu.house_id = p_house_id;

  -- 2. Acquire per-user identity lock (771903) BEFORE house locks
  if v_initial_user_id is not null then
    perform pg_catalog.pg_advisory_xact_lock(771903, pg_catalog.hashtext(v_initial_user_id::text));
  end if;

  -- 3. Acquire canonical house advisory lock (2102) BEFORE houses row lock
  if pg_catalog.length(v_clean_house_number) > 0 then
    v_house_lock := (2102::bigint << 32) | (pg_catalog.hashtext('house:' || v_clean_house_number)::bigint & 4294967295::bigint);
    perform pg_catalog.pg_advisory_xact_lock(v_house_lock);
  end if;

  -- 4. Lock target houses row FOR UPDATE
  select h.id, h.mahall_house_number, h.status, h.is_approved,
         h.mahall_ward_number, h.locality, h.phone_number, h.row_version
    into v_house
    from public.houses as h
   where h.id = p_house_id
     for update;

  if not found then
    raise exception 'Household not found: %', p_house_id
      using errcode = 'P0002';
  end if;

  if upper(pg_catalog.btrim(coalesce(v_house.mahall_house_number, ''))) <> v_clean_house_number then
    raise exception 'Canonical house number changed concurrently; please retry.'
      using errcode = '40001';
  end if;

  -- Re-read household owner under locks without lock-order inversion
  select hu.user_id
    into v_user_id
    from public.household_users as hu
   where hu.house_id = p_house_id;

  if v_user_id is not null and (v_initial_user_id is null or v_user_id <> v_initial_user_id) then
    if not pg_catalog.pg_try_advisory_xact_lock(771903, pg_catalog.hashtext(v_user_id::text)) then
      raise exception 'Household ownership changed concurrently; please retry.'
        using errcode = '40001';
    end if;
  end if;

  -- 5. Lock child household and member rows in deterministic order BEFORE any mutation
  perform 1
    from public.house_details as hd
   where hd.house_id = p_house_id
   order by hd.id
     for update;

  perform 1
    from public.members as m
   where m.house_id = p_house_id
   order by m.id
     for update;

  return pg_catalog.jsonb_build_object(
    'house_id', v_house.id,
    'mahall_house_number', v_house.mahall_house_number,
    'status', v_house.status,
    'is_approved', v_house.is_approved,
    'mahall_ward_number', v_house.mahall_ward_number,
    'locality', v_house.locality,
    'user_id', v_user_id
  );
end;
$$;

revoke all on function public.acquire_household_mutation_locks(uuid)
  from public, anon, authenticated, service_role;

-- Authoritative non-mutating evaluator of household + member completeness rules.
create or replace function public.compute_household_completeness(
  p_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_house record;
  v_details record;
  v_has_details boolean := false;
  v_has_head_name boolean := false;
  v_has_house_name boolean := false;
  v_has_valid_phone boolean := false;
  v_expected_count integer := null;
  v_has_expected_count boolean := false;
  v_actual_count integer := 0;
  v_incomplete_members integer := 0;
  v_has_at_least_one_member boolean := false;
  v_all_members_entered boolean := false;
  v_members_valid boolean := false;
  v_household_complete boolean := false;
  v_is_complete boolean := false;
  v_missing_fields text[] := array[]::text[];
begin
  select h.id, h.status, h.is_approved
    into v_house
    from public.houses as h
   where h.id = p_house_id;

  if not found then
    raise exception 'Household not found: %', p_house_id
      using errcode = 'P0002';
  end if;

  select hd.id, hd.head_name, hd.house_name, hd.phone_number, hd.expected_member_count
    into v_details
    from public.house_details as hd
   where hd.house_id = p_house_id
   limit 1;

  v_has_details := found;

  if v_has_details then
    v_has_head_name := pg_catalog.length(pg_catalog.btrim(coalesce(v_details.head_name, ''))) > 0;
    v_has_house_name := pg_catalog.length(pg_catalog.btrim(coalesce(v_details.house_name, ''))) > 0;
    v_has_valid_phone := public.normalize_indian_mobile(v_details.phone_number) is not null;
    v_expected_count := v_details.expected_member_count;
    v_has_expected_count := v_expected_count is not null and v_expected_count >= 1;
  end if;

  select
    count(*)::integer,
    count(*) filter (
      where pg_catalog.length(pg_catalog.btrim(coalesce(m.full_name, ''))) = 0
         or m.gender is null
         or m.gender not in ('Male', 'Female', 'Other')
    )::integer
  into v_actual_count, v_incomplete_members
  from public.members as m
  where m.house_id = p_house_id;

  v_actual_count := coalesce(v_actual_count, 0);
  v_incomplete_members := coalesce(v_incomplete_members, 0);

  v_household_complete :=
    v_has_head_name and v_has_house_name and v_has_valid_phone and v_has_expected_count;
  v_has_at_least_one_member := v_actual_count >= 1;
  v_all_members_entered :=
    v_has_expected_count and v_has_at_least_one_member and v_actual_count = v_expected_count;
  v_members_valid := v_has_at_least_one_member and v_incomplete_members = 0;
  v_is_complete := v_household_complete and v_all_members_entered and v_members_valid;

  if not v_has_head_name then
    v_missing_fields := array_append(v_missing_fields, 'head_name');
  end if;
  if not v_has_house_name then
    v_missing_fields := array_append(v_missing_fields, 'house_name');
  end if;
  if not v_has_valid_phone then
    v_missing_fields := array_append(v_missing_fields, 'phone_number');
  end if;
  if not v_has_expected_count then
    v_missing_fields := array_append(v_missing_fields, 'expected_member_count');
  end if;
  if not v_has_at_least_one_member or not v_all_members_entered then
    v_missing_fields := array_append(v_missing_fields, 'members');
  end if;
  if v_incomplete_members > 0 then
    v_missing_fields := array_append(v_missing_fields, 'member_details');
  end if;

  return pg_catalog.jsonb_build_object(
    'house_id', p_house_id,
    'household_status', v_house.status,
    'is_approved', coalesce(v_house.is_approved, false),
    'has_details', v_has_details,
    'has_head_name', v_has_head_name,
    'has_house_name', v_has_house_name,
    'has_valid_phone', v_has_valid_phone,
    'has_expected_member_count', v_has_expected_count,
    'expected_member_count', v_expected_count,
    'actual_member_count', v_actual_count,
    'has_at_least_one_member', v_has_at_least_one_member,
    'all_members_entered', v_all_members_entered,
    'incomplete_member_count', v_incomplete_members,
    'members_valid', v_members_valid,
    'household_complete', v_household_complete,
    'is_complete', v_is_complete,
    'missing_fields', pg_catalog.to_jsonb(v_missing_fields)
  );
end;
$$;

revoke all on function public.compute_household_completeness(uuid)
  from public, anon, authenticated, service_role;

-- Evaluates completeness under existing household locks and atomically transitions
-- draft -> pending (with is_approved = false) when all requirements pass.
-- Never downgrades pending/approved back to draft and never inserts artificial approvals.
create or replace function public.evaluate_and_apply_household_completion(
  p_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_comp jsonb;
  v_prev_status text;
  v_new_status text;
  v_is_approved boolean;
  v_is_complete boolean;
  v_transitioned boolean := false;
begin
  v_comp := public.compute_household_completeness(p_house_id);
  v_prev_status := v_comp ->> 'household_status';
  v_new_status := v_prev_status;
  v_is_approved := coalesce((v_comp ->> 'is_approved')::boolean, false);
  v_is_complete := coalesce((v_comp ->> 'is_complete')::boolean, false);

  if v_prev_status = 'draft' and v_is_complete then
    update public.houses
       set status = 'pending',
           is_approved = false
     where id = p_house_id
       and status = 'draft';

    if found then
      v_new_status := 'pending';
      v_is_approved := false;
      v_transitioned := true;
      v_comp := v_comp || pg_catalog.jsonb_build_object(
        'household_status', 'pending',
        'is_approved', false
      );
    end if;
  end if;

  return pg_catalog.jsonb_build_object(
    'household_status', v_new_status,
    'previous_status', v_prev_status,
    'is_approved', v_is_approved,
    'transitioned_to_pending', v_transitioned,
    'completeness', v_comp
  );
end;
$$;

revoke all on function public.evaluate_and_apply_household_completion(uuid)
  from public, anon, authenticated, service_role;

-- Shared house_details validator & mutation applier (called inside locked transaction)
create or replace function public.apply_house_details_mutation(
  p_house_id uuid,
  p_house_status text,
  p_official_ward text,
  p_official_locality text,
  p_mahall_house_number text,
  p_expected_row_version bigint,
  p_allow_insert boolean,
  p_updates jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing record;
  v_has_existing boolean := false;
  v_key text;
  v_val jsonb;
  v_str text;
  v_digits text;
  v_is_draft boolean := (p_house_status = 'draft');
  v_head_name text := null;
  v_father_name text := null;
  v_father_alive boolean := null;
  v_house_name text := null;
  v_ward_number text := null;
  v_locality text := null;
  v_phone_number text := null;
  v_whatsapp_number text := null;
  v_house_type text := null;
  v_ration_card_type text := null;
  v_expected_member_count integer := null;
  v_official_ward text;
  v_official_locality text;
  v_details_ward text;
  v_details_locality text;
  v_ward_changed boolean := false;
  v_locality_changed boolean := false;
  v_actual_members integer := 0;
  v_saved public.house_details%rowtype;
begin
  if p_updates is null or pg_catalog.jsonb_typeof(p_updates) <> 'object' then
    raise exception 'Updates payload must be a JSON object'
      using errcode = '22023';
  end if;

  if not exists (select 1 from pg_catalog.jsonb_object_keys(p_updates)) then
    raise exception 'Updates payload must include at least one editable field'
      using errcode = '22023';
  end if;

  for v_key in select k from pg_catalog.jsonb_object_keys(p_updates) as k loop
    if v_key not in (
      'head_name',
      'father_name',
      'father_alive',
      'house_name',
      'mahall_ward_number',
      'locality',
      'phone_number',
      'whatsapp_number',
      'house_type',
      'ration_card_type',
      'expected_member_count'
    ) then
      raise exception 'Field % is protected or not editable', v_key
        using errcode = '22023';
    end if;
  end loop;

  select hd.*
    into v_existing
    from public.house_details as hd
   where hd.house_id = p_house_id
   limit 1;
  v_has_existing := found;

  if not v_has_existing then
    if not p_allow_insert then
      raise exception 'Household details record does not exist yet for this household'
        using errcode = 'P0002';
    end if;
    if p_expected_row_version is not null then
      raise exception 'Version conflict: household details record was not found for expected row_version'
        using errcode = '40001';
    end if;
  else
    if p_expected_row_version is null then
      -- Signals lost-response first-insert retry recovery consistently with unique house_id index
      raise exception 'duplicate key value violates unique constraint "house_details_house_id_key"'
        using errcode = '23505';
    end if;
    if v_existing.row_version <> p_expected_row_version then
      raise exception 'This household record was modified by someone else. Reload the latest details before saving again.'
        using errcode = '40001';
    end if;

    v_head_name := v_existing.head_name;
    v_father_name := v_existing.father_name;
    v_father_alive := v_existing.father_alive;
    v_house_name := v_existing.house_name;
    v_ward_number := v_existing.mahall_ward_number;
    v_locality := v_existing.locality;
    v_phone_number := v_existing.phone_number;
    v_whatsapp_number := v_existing.whatsapp_number;
    v_house_type := v_existing.house_type;
    v_ration_card_type := v_existing.ration_card_type;
    v_expected_member_count := v_existing.expected_member_count;
  end if;

  v_official_ward := nullif(pg_catalog.btrim(coalesce(p_official_ward, '')), '');
  v_official_locality := nullif(pg_catalog.btrim(coalesce(p_official_locality, '')), '');

  if not v_has_existing then
    v_ward_number := v_official_ward;
    v_locality := v_official_locality;
  end if;

  -- Validate & normalize each supplied field
  if p_updates ? 'head_name' then
    v_val := p_updates -> 'head_name';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_head_name := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and pg_catalog.length(v_str) > 150 then
        raise exception 'Head name must not exceed 150 characters' using errcode = '22023';
      end if;
      v_head_name := v_str;
    else
      raise exception 'head_name must be a string or null' using errcode = '22023';
    end if;
    if not v_is_draft and v_head_name is null then
      raise exception 'Head name is required' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'father_name' then
    v_val := p_updates -> 'father_name';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_father_name := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and pg_catalog.length(v_str) > 150 then
        raise exception 'Father name must not exceed 150 characters' using errcode = '22023';
      end if;
      v_father_name := v_str;
    else
      raise exception 'father_name must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'father_alive' then
    v_val := p_updates -> 'father_alive';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_father_alive := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'boolean' then
      v_father_alive := (v_val #>> '{}')::boolean;
    else
      raise exception 'father_alive must be a boolean or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'house_name' then
    v_val := p_updates -> 'house_name';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_house_name := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and pg_catalog.length(v_str) > 150 then
        raise exception 'House name must not exceed 150 characters' using errcode = '22023';
      end if;
      v_house_name := v_str;
    else
      raise exception 'house_name must be a string or null' using errcode = '22023';
    end if;
    if not v_is_draft and v_house_name is null then
      raise exception 'House name is required' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'mahall_ward_number' then
    v_val := p_updates -> 'mahall_ward_number';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_str := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('1', '2', '3', '4') then
        raise exception 'Mahall ward number must be 1, 2, 3, or 4' using errcode = '22023';
      end if;
    else
      raise exception 'mahall_ward_number must be a string or null' using errcode = '22023';
    end if;
    if v_official_ward is not null and v_str is distinct from v_official_ward then
      raise exception 'Official house ward (%) cannot be changed', v_official_ward
        using errcode = 'P0004';
    end if;
    v_ward_changed := true;
    v_ward_number := v_str;
  end if;

  if p_updates ? 'locality' then
    v_val := p_updates -> 'locality';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_str := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and pg_catalog.length(v_str) > 120 then
        raise exception 'Locality must not exceed 120 characters' using errcode = '22023';
      end if;
    else
      raise exception 'locality must be a string or null' using errcode = '22023';
    end if;
    if v_official_locality is not null and v_str is distinct from v_official_locality then
      raise exception 'Official house locality (%) cannot be changed', v_official_locality
        using errcode = 'P0004';
    end if;
    v_locality_changed := true;
    v_locality := v_str;
  end if;

  if p_updates ? 'phone_number' then
    v_val := p_updates -> 'phone_number';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_str := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null then
        v_str := public.normalize_indian_mobile(v_str);
        if v_str is null then
          raise exception 'Household contact phone must be a valid 10-digit Indian mobile number'
            using errcode = '22023';
        end if;
      end if;
    else
      raise exception 'phone_number must be a valid 10-digit Indian mobile number'
        using errcode = '22023';
    end if;
    if not v_is_draft and v_str is null then
      raise exception 'Household contact phone is required' using errcode = '22023';
    end if;
    v_phone_number := v_str;
  end if;

  if p_updates ? 'whatsapp_number' then
    v_val := p_updates -> 'whatsapp_number';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_whatsapp_number := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is null then
        v_whatsapp_number := null;
      else
        if v_str ~ '[^0-9[:space:]+()-]' then
          raise exception 'WhatsApp number must contain 7 to 15 digits or be empty'
            using errcode = '22023';
        end if;
        v_digits := pg_catalog.regexp_replace(v_str, '[^0-9]', '', 'g');
        if v_digits !~ '^[0-9]{7,15}$' then
          raise exception 'WhatsApp number must contain 7 to 15 digits or be empty'
            using errcode = '22023';
        end if;
        v_whatsapp_number := v_digits;
      end if;
    else
      raise exception 'whatsapp_number must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'house_type' then
    v_val := p_updates -> 'house_type';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_house_type := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Oodu', 'Terrace', 'Rented') then
        raise exception 'house_type must be Oodu, Terrace, Rented, or null'
          using errcode = '22023';
      end if;
      v_house_type := v_str;
    else
      raise exception 'house_type must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'ration_card_type' then
    v_val := p_updates -> 'ration_card_type';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_ration_card_type := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in (
        'Yellow (BPL)', 'Pink (AAY)', 'Blue (APL)', 'White (NPHH)'
      ) then
        raise exception 'Invalid ration_card_type' using errcode = '22023';
      end if;
      v_ration_card_type := v_str;
    else
      raise exception 'ration_card_type must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'expected_member_count' then
    if not v_is_draft then
      raise exception 'Expected member count cannot be set or changed directly after submission or approval.'
        using errcode = 'P0004';
    end if;
    v_val := p_updates -> 'expected_member_count';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_expected_member_count := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'number'
      and (v_val #>> '{}') ~ '^[0-9]+$'
      and pg_catalog.length(v_val #>> '{}') <= 9 then
      v_expected_member_count := (v_val #>> '{}')::integer;
      if v_expected_member_count < 1 then
        raise exception 'Expected member count must be at least 1'
          using errcode = '22023';
      end if;
    else
      raise exception 'Expected member count must be a whole number of 1 or more or null'
        using errcode = '22023';
    end if;
  end if;

  -- Check stored official ward/locality conflict resolution on updates
  if v_has_existing then
    v_details_ward := nullif(pg_catalog.btrim(coalesce(v_existing.mahall_ward_number, '')), '');
    v_details_locality := nullif(pg_catalog.btrim(coalesce(v_existing.locality, '')), '');
    if (
      v_official_ward is not null and
      v_details_ward is not null and
      v_official_ward <> v_details_ward and
      coalesce(v_ward_number, '') <> v_official_ward
    ) or (
      v_official_locality is not null and
      v_details_locality is not null and
      v_official_locality <> v_details_locality and
      coalesce(v_locality, '') <> v_official_locality
    ) then
      raise exception 'Stored household ward or locality conflicts with the official house assignment. Reconcile with the official house values before saving.'
        using errcode = 'P0004';
    end if;
  end if;

  -- Validate ward/locality compatibility when either changed
  if v_locality_changed and v_locality is not null then
    if coalesce(v_ward_number, v_official_ward) is null or
       not public.is_valid_mahall_ward_locality(coalesce(v_ward_number, v_official_ward), v_locality) then
      raise exception 'Selected locality is not valid for the selected ward'
        using errcode = '22023';
    end if;
  elsif v_ward_changed and not v_locality_changed and v_locality is not null then
    if v_ward_number is null then
      raise exception 'Clear locality before clearing ward number' using errcode = '22023';
    end if;
    if not public.is_valid_mahall_ward_locality(v_ward_number, v_locality) then
      raise exception 'Existing locality does not belong to the selected ward'
        using errcode = '22023';
    end if;
  end if;

  -- Post-submission / approved core integrity & member-count consistency
  if not v_is_draft then
    if pg_catalog.length(pg_catalog.btrim(coalesce(v_head_name, ''))) = 0 then
      raise exception 'Head name is required' using errcode = '22023';
    end if;
    if pg_catalog.length(pg_catalog.btrim(coalesce(v_house_name, ''))) = 0 then
      raise exception 'House name is required' using errcode = '22023';
    end if;
    if public.normalize_indian_mobile(v_phone_number) is null then
      raise exception 'Household contact phone must be a valid 10-digit Indian mobile number'
        using errcode = '22023';
    end if;

    if v_expected_member_count is not null then
      select count(*)::integer
        into v_actual_members
        from public.members as m
       where m.house_id = p_house_id;

      if v_actual_members >= 1 and v_expected_member_count <> v_actual_members then
        raise exception 'Submitted or approved household currently has % registered member(s); expected member count must match (%).',
          v_actual_members, v_actual_members
          using errcode = 'P0004';
      end if;
    end if;
  end if;

  if not v_has_existing then
    insert into public.house_details (
      house_id,
      mahall_house_number,
      head_name,
      father_name,
      father_alive,
      house_name,
      mahall_ward_number,
      locality,
      phone_number,
      whatsapp_number,
      house_type,
      ration_card_type,
      expected_member_count
    )
    values (
      p_house_id,
      p_mahall_house_number,
      v_head_name,
      v_father_name,
      v_father_alive,
      v_house_name,
      v_ward_number,
      v_locality,
      v_phone_number,
      v_whatsapp_number,
      v_house_type,
      v_ration_card_type,
      v_expected_member_count
    )
    returning * into v_saved;
  else
    update public.house_details
       set head_name = v_head_name,
           father_name = v_father_name,
           father_alive = v_father_alive,
           house_name = v_house_name,
           mahall_ward_number = v_ward_number,
           locality = v_locality,
           phone_number = v_phone_number,
           whatsapp_number = v_whatsapp_number,
           house_type = v_house_type,
           ration_card_type = v_ration_card_type,
           expected_member_count = v_expected_member_count
     where id = v_existing.id
       and house_id = p_house_id
       and row_version = p_expected_row_version
    returning * into v_saved;

    if not found then
      raise exception 'This household record was modified by someone else. Reload the latest details before saving again.'
        using errcode = '40001';
    end if;
  end if;

  return pg_catalog.jsonb_build_object(
    'id', v_saved.id,
    'house_id', v_saved.house_id,
    'mahall_house_number', v_saved.mahall_house_number,
    'head_name', v_saved.head_name,
    'father_name', v_saved.father_name,
    'father_alive', v_saved.father_alive,
    'house_name', v_saved.house_name,
    'mahall_ward_number', v_saved.mahall_ward_number,
    'locality', v_saved.locality,
    'phone_number', v_saved.phone_number,
    'whatsapp_number', v_saved.whatsapp_number,
    'house_type', v_saved.house_type,
    'ration_card_type', v_saved.ration_card_type,
    'expected_member_count', v_saved.expected_member_count,
    'row_version', v_saved.row_version,
    'updated_at', v_saved.updated_at
  );
end;
$$;

revoke all on function public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)
  from public, anon, authenticated, service_role;

-- ============================================================================
-- 5. Transactional Household Owner RPCs (authenticated)
-- ============================================================================
create or replace function public.autosave_house_details(
  p_house_id uuid,
  p_expected_row_version bigint default null,
  p_updates jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller_uid uuid := auth.uid();
  v_locks jsonb;
  v_owner_uid text;
  v_house_status text;
  v_details_json jsonb;
  v_eval jsonb;
begin
  if v_caller_uid is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  -- Lock strictly in global order BEFORE any reads for mutation or child writes
  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_owner_uid := v_locks ->> 'user_id';
  v_house_status := coalesce(v_locks ->> 'status', '');

  if v_owner_uid is null or v_owner_uid <> v_caller_uid::text then
    raise exception 'Forbidden: caller is not the registered owner of this household'
      using errcode = '42501';
  end if;

  if v_house_status not in ('draft', 'pending', 'approved') then
    raise exception 'Household cannot be edited in its current status (%).', v_house_status
      using errcode = 'P0004';
  end if;

  v_details_json := public.apply_house_details_mutation(
    p_house_id,
    v_house_status,
    v_locks ->> 'mahall_ward_number',
    v_locks ->> 'locality',
    v_locks ->> 'mahall_house_number',
    p_expected_row_version,
    true,
    p_updates
  );

  v_eval := public.evaluate_and_apply_household_completion(p_house_id);

  return pg_catalog.jsonb_build_object(
    'details', v_details_json,
    'household_status', v_eval ->> 'household_status',
    'previous_status', v_eval ->> 'previous_status',
    'is_approved', coalesce((v_eval ->> 'is_approved')::boolean, false),
    'transitioned_to_pending', coalesce((v_eval ->> 'transitioned_to_pending')::boolean, false),
    'completeness', v_eval -> 'completeness'
  );
end;
$$;

revoke all on function public.autosave_house_details(uuid, bigint, jsonb)
  from public, anon, service_role;
grant execute on function public.autosave_house_details(uuid, bigint, jsonb)
  to authenticated;

create or replace function public.autosave_member(
  p_house_id uuid,
  p_member_id uuid,
  p_is_update boolean,
  p_expected_row_version bigint default null,
  p_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller_uid uuid := auth.uid();
  v_locks jsonb;
  v_owner_uid text;
  v_house_status text;
  v_is_draft boolean := false;
  v_key text;
  v_val jsonb;
  v_str text;
  v_existing public.members%rowtype;
  v_other_member_house uuid;
  v_full_name text := null;
  v_gender text := null;
  v_dob date := null;
  v_age integer := null;
  v_relation text := null;
  v_marital_status text := null;
  v_education text := null;
  v_occupation text := null;
  v_madrasa_education text := null;
  v_is_bedridden boolean := null;
  v_has_cancer boolean := null;
  v_has_kidney_disease boolean := null;
  v_has_serious_illness boolean := null;
  v_has_disability boolean := null;
  v_has_other_health boolean := null;
  v_other_health_details text := null;
  v_is_orphan boolean := null;
  v_blood_group text := null;
  v_interested_blood boolean := null;
  v_remarks text := null;
  v_saved public.members%rowtype;
  v_details_row_version bigint := null;
  v_eval jsonb;
begin
  if v_caller_uid is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null or p_member_id is null then
    raise exception 'Missing house_id or member_id' using errcode = '22023';
  end if;

  if p_payload is null or pg_catalog.jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Member payload must be a JSON object' using errcode = '22023';
  end if;

  if not exists (select 1 from pg_catalog.jsonb_object_keys(p_payload)) then
    raise exception 'Member payload must include at least one field' using errcode = '22023';
  end if;

  for v_key in select k from pg_catalog.jsonb_object_keys(p_payload) as k loop
    if v_key not in (
      'full_name',
      'gender',
      'date_of_birth',
      'age',
      'relation',
      'marital_status',
      'education',
      'occupation',
      'madrasa_education',
      'is_bedridden',
      'has_cancer',
      'has_kidney_disease',
      'has_serious_illness',
      'has_disability_over_40_percent',
      'has_other_health_condition',
      'other_health_condition_details',
      'is_orphan_under_18',
      'blood_group',
      'interested_in_blood_donation',
      'remarks'
    ) then
      raise exception 'Field % is protected or not editable', v_key
        using errcode = '22023';
    end if;
  end loop;

  -- Lock strictly in global order BEFORE reading or modifying member/house rows
  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_owner_uid := v_locks ->> 'user_id';
  v_house_status := coalesce(v_locks ->> 'status', '');
  v_is_draft := (v_house_status = 'draft');

  if v_owner_uid is null or v_owner_uid <> v_caller_uid::text then
    raise exception 'Forbidden: caller is not the registered owner of this household'
      using errcode = '42501';
  end if;

  if v_house_status not in ('draft', 'pending', 'approved') then
    raise exception 'Household members cannot be edited in current household status (%).', v_house_status
      using errcode = 'P0004';
  end if;

  if p_is_update then
    if p_expected_row_version is null or p_expected_row_version < 1 then
      raise exception 'Valid expected_row_version is required for member update'
        using errcode = '40001';
    end if;

    select m.*
      into v_existing
      from public.members as m
     where m.id = p_member_id
       and m.house_id = p_house_id;

    if not found then
      raise exception 'Version conflict: member record no longer exists or moved'
        using errcode = '40001';
    end if;

    if v_existing.row_version <> p_expected_row_version then
      raise exception 'Member record changed elsewhere; reload before saving again.'
        using errcode = '40001';
    end if;

    v_full_name := v_existing.full_name;
    v_gender := v_existing.gender;
    v_dob := v_existing.date_of_birth;
    v_age := v_existing.age;
    v_relation := v_existing.relation;
    v_marital_status := v_existing.marital_status;
    v_education := v_existing.education;
    v_occupation := v_existing.occupation;
    v_madrasa_education := v_existing.madrasa_education;
    v_is_bedridden := v_existing.is_bedridden;
    v_has_cancer := v_existing.has_cancer;
    v_has_kidney_disease := v_existing.has_kidney_disease;
    v_has_serious_illness := v_existing.has_serious_illness;
    v_has_disability := v_existing.has_disability_over_40_percent;
    v_has_other_health := v_existing.has_other_health_condition;
    v_other_health_details := v_existing.other_health_condition_details;
    v_is_orphan := v_existing.is_orphan_under_18;
    v_blood_group := v_existing.blood_group;
    v_interested_blood := v_existing.interested_in_blood_donation;
    v_remarks := v_existing.remarks;
  else
    select m.house_id
      into v_other_member_house
      from public.members as m
     where m.id = p_member_id;

    if found then
      if v_other_member_house = p_house_id then
        -- Match unique pkey retry semantics cleanly for lost-response recovery
        raise exception 'duplicate key value violates unique constraint "members_pkey"'
          using errcode = '23505';
      else
        raise exception 'Forbidden: member ID belongs to another household'
          using errcode = '42501';
      end if;
    end if;
  end if;

  if p_payload ? 'full_name' then
    v_val := p_payload -> 'full_name';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_full_name := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and pg_catalog.length(v_str) > 150 then
        raise exception 'Full name must not exceed 150 characters' using errcode = '22023';
      end if;
      v_full_name := v_str;
    else
      raise exception 'full_name must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'gender' then
    v_val := p_payload -> 'gender';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_gender := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Male', 'Female', 'Other') then
        raise exception 'Gender must be Male, Female, or Other' using errcode = '22023';
      end if;
      v_gender := v_str;
    else
      raise exception 'gender must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'date_of_birth' then
    v_val := p_payload -> 'date_of_birth';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_dob := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is null then
        v_dob := null;
      elsif v_str ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        v_dob := v_str::date;
      else
        raise exception 'date_of_birth must be YYYY-MM-DD' using errcode = '22023';
      end if;
    else
      raise exception 'date_of_birth must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'age' then
    v_val := p_payload -> 'age';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_age := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'number'
      and (v_val #>> '{}') ~ '^[0-9]+$'
      and pg_catalog.length(v_val #>> '{}') <= 4 then
      v_age := (v_val #>> '{}')::integer;
      if v_age < 0 or v_age > 130 then
        raise exception 'Age must be a whole number from 0 to 130' using errcode = '22023';
      end if;
    else
      raise exception 'Age must be a whole number from 0 to 130 or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'relation' then
    v_val := p_payload -> 'relation';
    v_relation := case
      when pg_catalog.jsonb_typeof(v_val) = 'null' then null
      when pg_catalog.jsonb_typeof(v_val) = 'string' then nullif(pg_catalog.btrim(v_val #>> '{}'), '')
      else null
    end;
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'string') then
      raise exception 'relation must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'marital_status' then
    v_val := p_payload -> 'marital_status';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_marital_status := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Single', 'Married', 'Divorced', 'Widowed') then
        raise exception 'Invalid marital_status' using errcode = '22023';
      end if;
      v_marital_status := v_str;
    else
      raise exception 'marital_status must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'education' then
    v_val := p_payload -> 'education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'occupation' then
    v_val := p_payload -> 'occupation';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'occupation must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'madrasa_education' then
    v_val := p_payload -> 'madrasa_education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_madrasa_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_madrasa_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'madrasa_education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'is_bedridden' then
    v_val := p_payload -> 'is_bedridden';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'is_bedridden must be boolean or null' using errcode = '22023';
    end if;
    v_is_bedridden := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_payload ? 'has_cancer' then
    v_val := p_payload -> 'has_cancer';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_cancer must be boolean or null' using errcode = '22023';
    end if;
    v_has_cancer := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_payload ? 'has_kidney_disease' then
    v_val := p_payload -> 'has_kidney_disease';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_kidney_disease must be boolean or null' using errcode = '22023';
    end if;
    v_has_kidney_disease := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_payload ? 'has_serious_illness' then
    v_val := p_payload -> 'has_serious_illness';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_serious_illness must be boolean or null' using errcode = '22023';
    end if;
    v_has_serious_illness := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_payload ? 'has_disability_over_40_percent' then
    v_val := p_payload -> 'has_disability_over_40_percent';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_disability_over_40_percent must be boolean or null' using errcode = '22023';
    end if;
    v_has_disability := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_payload ? 'has_other_health_condition' then
    v_val := p_payload -> 'has_other_health_condition';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_other_health_condition must be boolean or null' using errcode = '22023';
    end if;
    v_has_other_health := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_payload ? 'other_health_condition_details' then
    v_val := p_payload -> 'other_health_condition_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_other_health_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_other_health_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'other_health_condition_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'is_orphan_under_18' then
    v_val := p_payload -> 'is_orphan_under_18';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'is_orphan_under_18 must be boolean or null' using errcode = '22023';
    end if;
    v_is_orphan := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_payload ? 'blood_group' then
    v_val := p_payload -> 'blood_group';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_blood_group := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-') then
        raise exception 'Invalid blood_group' using errcode = '22023';
      end if;
      v_blood_group := v_str;
    else
      raise exception 'blood_group must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'interested_in_blood_donation' then
    v_val := p_payload -> 'interested_in_blood_donation';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'interested_in_blood_donation must be boolean or null' using errcode = '22023';
    end if;
    v_interested_blood := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_payload ? 'remarks' then
    v_val := p_payload -> 'remarks';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_remarks := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_remarks := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'remarks must be a string or null' using errcode = '22023';
    end if;
  end if;

  -- Post-submission / approved member core integrity enforcement
  if not v_is_draft then
    if pg_catalog.length(pg_catalog.btrim(coalesce(v_full_name, ''))) = 0 then
      raise exception 'Member full name is required for pending or approved households'
        using errcode = '22023';
    end if;
    if v_gender is null or v_gender not in ('Male', 'Female', 'Other') then
      raise exception 'Member gender (Male, Female, or Other) is required for pending or approved households'
        using errcode = '22023';
    end if;
  end if;

  if not p_is_update then
    insert into public.members (
      id,
      house_id,
      full_name,
      gender,
      date_of_birth,
      age,
      relation,
      marital_status,
      education,
      occupation,
      madrasa_education,
      is_bedridden,
      has_cancer,
      has_kidney_disease,
      has_serious_illness,
      has_disability_over_40_percent,
      has_other_health_condition,
      other_health_condition_details,
      is_orphan_under_18,
      blood_group,
      interested_in_blood_donation,
      remarks
    )
    values (
      p_member_id,
      p_house_id,
      v_full_name,
      v_gender,
      v_dob,
      v_age,
      v_relation,
      v_marital_status,
      v_education,
      v_occupation,
      v_madrasa_education,
      v_is_bedridden,
      v_has_cancer,
      v_has_kidney_disease,
      v_has_serious_illness,
      v_has_disability,
      v_has_other_health,
      v_other_health_details,
      v_is_orphan,
      v_blood_group,
      v_interested_blood,
      v_remarks
    )
    returning * into v_saved;

    -- Keep non-NULL expected_member_count synchronized on legitimate post-submission additions
    -- without shrinking any pending count above current members.
    if not v_is_draft then
      update public.house_details
         set expected_member_count = pg_catalog.greatest(
               expected_member_count,
               (
                 select count(*)::integer
                   from public.members as m
                  where m.house_id = p_house_id
               )
             )
       where house_id = p_house_id
         and expected_member_count is not null
      returning row_version into v_details_row_version;
    end if;
  else
    update public.members
       set full_name = v_full_name,
           gender = v_gender,
           date_of_birth = v_dob,
           age = v_age,
           relation = v_relation,
           marital_status = v_marital_status,
           education = v_education,
           occupation = v_occupation,
           madrasa_education = v_madrasa_education,
           is_bedridden = v_is_bedridden,
           has_cancer = v_has_cancer,
           has_kidney_disease = v_has_kidney_disease,
           has_serious_illness = v_has_serious_illness,
           has_disability_over_40_percent = v_has_disability,
           has_other_health_condition = v_has_other_health,
           other_health_condition_details = v_other_health_details,
           is_orphan_under_18 = v_is_orphan,
           blood_group = v_blood_group,
           interested_in_blood_donation = v_interested_blood,
           remarks = v_remarks
     where id = p_member_id
       and house_id = p_house_id
       and row_version = p_expected_row_version
    returning * into v_saved;

    if not found then
      raise exception 'Member record changed elsewhere; reload before saving again.'
        using errcode = '40001';
    end if;
  end if;

  v_eval := public.evaluate_and_apply_household_completion(p_house_id);

  return pg_catalog.jsonb_build_object(
    'member', pg_catalog.jsonb_build_object(
      'id', v_saved.id,
      'house_id', v_saved.house_id,
      'full_name', v_saved.full_name,
      'gender', v_saved.gender,
      'date_of_birth', v_saved.date_of_birth,
      'age', v_saved.age,
      'row_version', v_saved.row_version,
      'updated_at', v_saved.updated_at
    ),
    'details_row_version', v_details_row_version,
    'household_status', v_eval ->> 'household_status',
    'previous_status', v_eval ->> 'previous_status',
    'is_approved', coalesce((v_eval ->> 'is_approved')::boolean, false),
    'transitioned_to_pending', coalesce((v_eval ->> 'transitioned_to_pending')::boolean, false),
    'completeness', v_eval -> 'completeness'
  );
end;
$$;

revoke all on function public.autosave_member(uuid, uuid, boolean, bigint, jsonb)
  from public, anon, service_role;
grant execute on function public.autosave_member(uuid, uuid, boolean, bigint, jsonb)
  to authenticated;

create or replace function public.delete_member_safely(
  p_house_id uuid,
  p_member_id uuid,
  p_expected_row_version bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller_uid uuid := auth.uid();
  v_locks jsonb;
  v_owner_uid text;
  v_house_status text;
  v_member record;
  v_total_before integer := 0;
  v_details_row_version bigint := null;
  v_eval jsonb;
begin
  if v_caller_uid is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null or p_member_id is null then
    raise exception 'Missing house_id or member_id' using errcode = '22023';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_owner_uid := v_locks ->> 'user_id';
  v_house_status := coalesce(v_locks ->> 'status', '');

  if v_owner_uid is null or v_owner_uid <> v_caller_uid::text then
    raise exception 'Forbidden: caller is not the registered owner of this household'
      using errcode = '42501';
  end if;

  if v_house_status not in ('draft', 'pending', 'approved') then
    raise exception 'Members cannot be deleted in current household status (%).', v_house_status
      using errcode = 'P0004';
  end if;

  select m.id, m.row_version
    into v_member
    from public.members as m
   where m.id = p_member_id
     and m.house_id = p_house_id;

  if not found then
    raise exception 'Member not found: %', p_member_id
      using errcode = 'P0002';
  end if;

  if p_expected_row_version is not null and v_member.row_version <> p_expected_row_version then
    raise exception 'Member record changed elsewhere; refresh before deleting.'
      using errcode = '40001';
  end if;

  select count(*)::integer
    into v_total_before
    from public.members as m
   where m.house_id = p_house_id;

  if v_house_status in ('pending', 'approved') and v_total_before <= 1 then
    raise exception 'A submitted or approved household must retain at least one family member.'
      using errcode = 'P0004';
  end if;

  delete from public.members
   where id = p_member_id
     and house_id = p_house_id;

  if v_house_status in ('pending', 'approved') then
    update public.house_details
       set expected_member_count = (
         select count(*)::integer
           from public.members as m
          where m.house_id = p_house_id
       )
     where house_id = p_house_id
       and expected_member_count is not null
       and expected_member_count = v_total_before
    returning row_version into v_details_row_version;
  end if;

  v_eval := public.evaluate_and_apply_household_completion(p_house_id);

  return pg_catalog.jsonb_build_object(
    'deleted', true,
    'member_id', p_member_id,
    'details_row_version', v_details_row_version,
    'household_status', v_eval ->> 'household_status',
    'previous_status', v_eval ->> 'previous_status',
    'is_approved', coalesce((v_eval ->> 'is_approved')::boolean, false),
    'transitioned_to_pending', coalesce((v_eval ->> 'transitioned_to_pending')::boolean, false),
    'completeness', v_eval -> 'completeness'
  );
end;
$$;

revoke all on function public.delete_member_safely(uuid, uuid, bigint)
  from public, anon, service_role;
grant execute on function public.delete_member_safely(uuid, uuid, bigint)
  to authenticated;

create or replace function public.get_household_completion_status(
  p_house_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_caller_uid uuid := auth.uid();
  v_is_owner boolean := false;
  v_is_staff boolean := false;
  v_comp jsonb;
begin
  if v_caller_uid is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null then
    raise exception 'Missing house_id' using errcode = '22023';
  end if;

  select exists (
    select 1
      from public.household_users as hu
     where hu.house_id = p_house_id
       and hu.user_id = v_caller_uid
  ) into v_is_owner;

  if not v_is_owner then
    select exists (
      select 1
        from public.committee_members as cm
       where cm.user_id = v_caller_uid
         and cm.is_active = true
         and cm.role in ('admin', 'committee')
    ) into v_is_staff;
  end if;

  if not v_is_owner and not v_is_staff then
    raise exception 'Forbidden: caller is not authorized to read this household status'
      using errcode = '42501';
  end if;

  v_comp := public.compute_household_completeness(p_house_id);

  return pg_catalog.jsonb_build_object(
    'household_status', v_comp ->> 'household_status',
    'is_approved', coalesce((v_comp ->> 'is_approved')::boolean, false),
    'completeness', v_comp
  );
end;
$$;

revoke all on function public.get_household_completion_status(uuid)
  from public, anon, service_role;
grant execute on function public.get_household_completion_status(uuid)
  to authenticated;

-- ============================================================================
-- 6. Replace submit_household_for_approval(uuid) With Locked Unified Evaluator
-- ============================================================================
create or replace function public.submit_household_for_approval(
  p_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller_uid uuid := auth.uid();
  v_locks jsonb;
  v_owner_uid text;
  v_house_status text;
  v_eval jsonb;
  v_comp jsonb;
begin
  if v_caller_uid is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null then
    raise exception 'Missing house_id' using errcode = '22023';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_owner_uid := v_locks ->> 'user_id';
  v_house_status := coalesce(v_locks ->> 'status', '');

  if v_owner_uid is null or v_owner_uid <> v_caller_uid::text then
    raise exception 'Forbidden: caller is not the registered owner of this household'
      using errcode = '42501';
  end if;

  if v_house_status = 'pending' then
    v_comp := public.compute_household_completeness(p_house_id);
    return pg_catalog.jsonb_build_object(
      'success', true,
      'house_id', p_house_id,
      'mahall_house_number', v_locks ->> 'mahall_house_number',
      'status', 'pending',
      'household_status', 'pending',
      'already_submitted', true,
      'completeness', v_comp,
      'message', 'Household is already pending committee review'
    );
  end if;

  if v_house_status <> 'draft' then
    raise exception 'Household cannot be submitted: current status is "%"', v_house_status
      using errcode = 'P0004';
  end if;

  v_eval := public.evaluate_and_apply_household_completion(p_house_id);
  v_comp := v_eval -> 'completeness';

  if (v_eval ->> 'household_status') <> 'pending' then
    if not coalesce((v_comp ->> 'has_details')::boolean, false) then
      raise exception 'Household details must be filled before submission';
    elsif not coalesce((v_comp ->> 'has_head_name')::boolean, false) or
          not coalesce((v_comp ->> 'has_house_name')::boolean, false) or
          not coalesce((v_comp ->> 'has_valid_phone')::boolean, false) then
      raise exception 'Head of family name, house name, and valid contact phone are required';
    elsif not coalesce((v_comp ->> 'has_expected_member_count')::boolean, false) then
      raise exception 'Expected number of household members must be entered before submission';
    elsif not coalesce((v_comp ->> 'has_at_least_one_member')::boolean, false) then
      raise exception 'At least one family member record is required before submission';
    elsif not coalesce((v_comp ->> 'all_members_entered')::boolean, false) then
      raise exception 'Registered member count (%) does not match expected member count (%)',
        v_comp ->> 'actual_member_count',
        v_comp ->> 'expected_member_count';
    else
      raise exception 'All family members must have a nonblank full name and valid gender (Male, Female, or Other)';
    end if;
  end if;

  return pg_catalog.jsonb_build_object(
    'success', true,
    'house_id', p_house_id,
    'mahall_house_number', v_locks ->> 'mahall_house_number',
    'status', 'pending',
    'household_status', 'pending',
    'already_submitted', false,
    'completeness', v_comp,
    'message', 'Household submitted for approval successfully'
  );
end;
$$;

revoke all on function public.submit_household_for_approval(uuid)
  from public, anon, service_role;
grant execute on function public.submit_household_for_approval(uuid)
  to authenticated;

-- ============================================================================
-- 7. Service-Role Committee/Admin Transactional RPCs (service_role only)
-- ============================================================================
create or replace function public.staff_save_house_details(
  p_staff_user_id uuid,
  p_house_id uuid,
  p_expected_row_version bigint,
  p_updates jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff record;
  v_locks jsonb;
  v_house_status text;
  v_details_json jsonb;
  v_eval jsonb;
  v_house_row record;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
   limit 1;

  if not found or coalesce(v_staff.is_active, false) is false or
     v_staff.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  if p_expected_row_version is null or p_expected_row_version < 1 then
    raise exception 'Valid integer expected_row_version is required'
      using errcode = '22023';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_house_status := coalesce(v_locks ->> 'status', '');

  if v_house_status not in ('draft', 'pending', 'approved') then
    raise exception 'Household details cannot be edited in its current status.'
      using errcode = 'P0004';
  end if;

  v_details_json := public.apply_house_details_mutation(
    p_house_id,
    v_house_status,
    v_locks ->> 'mahall_ward_number',
    v_locks ->> 'locality',
    v_locks ->> 'mahall_house_number',
    p_expected_row_version,
    false,
    p_updates
  );

  v_eval := public.evaluate_and_apply_household_completion(p_house_id);

  select h.id, h.mahall_house_number, h.status, h.is_approved,
         h.mahall_ward_number, h.locality
    into v_house_row
    from public.houses as h
   where h.id = p_house_id;

  return pg_catalog.jsonb_build_object(
    'details', v_details_json,
    'household', pg_catalog.jsonb_build_object(
      'id', v_house_row.id,
      'mahall_house_number', v_house_row.mahall_house_number,
      'status', v_house_row.status,
      'is_approved', coalesce(v_house_row.is_approved, false),
      'mahall_ward_number', v_house_row.mahall_ward_number,
      'locality', v_house_row.locality
    ),
    'household_status', v_eval ->> 'household_status',
    'previous_status', v_eval ->> 'previous_status',
    'transitioned_to_pending', coalesce((v_eval ->> 'transitioned_to_pending')::boolean, false),
    'completeness', v_eval -> 'completeness'
  );
end;
$$;

revoke all on function public.staff_save_house_details(uuid, uuid, bigint, jsonb)
  from public, anon, authenticated;
grant execute on function public.staff_save_house_details(uuid, uuid, bigint, jsonb)
  to service_role;

create or replace function public.staff_submit_household(
  p_staff_user_id uuid,
  p_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff record;
  v_locks jsonb;
  v_house_status text;
  v_eval jsonb;
  v_comp jsonb;
  v_house_row record;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
   limit 1;

  if not found or coalesce(v_staff.is_active, false) is false or
     v_staff.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_house_status := coalesce(v_locks ->> 'status', '');

  if v_house_status <> 'draft' or coalesce((v_locks ->> 'is_approved')::boolean, false) is true then
    raise exception 'Only unapproved draft households can be submitted'
      using errcode = 'P0004';
  end if;

  v_eval := public.evaluate_and_apply_household_completion(p_house_id);
  v_comp := v_eval -> 'completeness';

  if (v_eval ->> 'household_status') <> 'pending' then
    if not coalesce((v_comp ->> 'has_details')::boolean, false) or
       not coalesce((v_comp ->> 'has_head_name')::boolean, false) or
       not coalesce((v_comp ->> 'has_house_name')::boolean, false) or
       not coalesce((v_comp ->> 'has_valid_phone')::boolean, false) then
      raise exception 'Complete head name, house name, and valid contact phone before submitting'
        using errcode = '22023';
    elsif not coalesce((v_comp ->> 'has_expected_member_count')::boolean, false) then
      raise exception 'Set expected member count before submitting'
        using errcode = '22023';
    elsif not coalesce((v_comp ->> 'has_at_least_one_member')::boolean, false) then
      raise exception 'Add at least one family member before submitting for approval'
        using errcode = '22023';
    elsif not coalesce((v_comp ->> 'all_members_entered')::boolean, false) then
      raise exception 'Registered member count (%) does not match expected member count (%)',
        v_comp ->> 'actual_member_count',
        v_comp ->> 'expected_member_count'
        using errcode = '22023';
    else
      raise exception 'All family members must have a full name and valid gender (Male, Female, or Other) before submitting'
        using errcode = '22023';
    end if;
  end if;

  select h.id, h.status, h.is_approved
    into v_house_row
    from public.houses as h
   where h.id = p_house_id;

  return pg_catalog.jsonb_build_object(
    'household', pg_catalog.jsonb_build_object(
      'id', v_house_row.id,
      'status', v_house_row.status,
      'is_approved', coalesce(v_house_row.is_approved, false)
    ),
    'completeness', v_comp
  );
end;
$$;

revoke all on function public.staff_submit_household(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.staff_submit_household(uuid, uuid)
  to service_role;

create or replace function public.staff_get_household_completeness(
  p_house_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return public.compute_household_completeness(p_house_id);
end;
$$;

revoke all on function public.staff_get_household_completeness(uuid)
  from public, anon, authenticated;
grant execute on function public.staff_get_household_completeness(uuid)
  to service_role;

-- Transactional Committee/Admin approval: acquires global household mutation
-- locks, verifies pending state + complete household/member requirements in the
-- same transaction, and preserves existing approvals table lifecycle.
create or replace function public.staff_approve_household(
  p_staff_user_id uuid,
  p_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff record;
  v_locks jsonb;
  v_house_status text;
  v_is_approved boolean;
  v_comp jsonb;
  v_approved_row record;
  v_err_msg text;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null then
    raise exception 'Valid household ID is required' using errcode = '22023';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
   limit 1;

  if not found or coalesce(v_staff.is_active, false) is false or
     v_staff.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_house_status := coalesce(v_locks ->> 'status', '');
  v_is_approved := coalesce((v_locks ->> 'is_approved')::boolean, false);

  if v_house_status = 'approved' or v_is_approved then
    raise exception 'Household is already approved'
      using errcode = 'P0004', hint = 'ALREADY_APPROVED';
  end if;

  if v_house_status <> 'pending' then
    raise exception 'Household must be pending review before it can be approved'
      using errcode = 'P0004', hint = 'INVALID_STATUS';
  end if;

  v_comp := public.compute_household_completeness(p_house_id);

  if not coalesce((v_comp ->> 'is_complete')::boolean, false) then
    if not coalesce((v_comp ->> 'has_details')::boolean, false) or
       not coalesce((v_comp ->> 'has_head_name')::boolean, false) or
       not coalesce((v_comp ->> 'has_house_name')::boolean, false) or
       not coalesce((v_comp ->> 'has_valid_phone')::boolean, false) then
      v_err_msg := 'Household cannot be approved: complete head name, house name, and valid contact phone first.';
    elsif not coalesce((v_comp ->> 'has_expected_member_count')::boolean, false) then
      v_err_msg := 'Household cannot be approved: expected number of members is missing. Reconcile the expected member count first.';
    elsif not coalesce((v_comp ->> 'has_at_least_one_member')::boolean, false) then
      v_err_msg := 'Household cannot be approved: at least one family member is required.';
    elsif not coalesce((v_comp ->> 'all_members_entered')::boolean, false) then
      v_err_msg := format(
        'Household cannot be approved: registered member count (%s) does not match expected member count (%s).',
        v_comp ->> 'actual_member_count',
        v_comp ->> 'expected_member_count'
      );
    else
      v_err_msg := format(
        'Household cannot be approved: %s family member(s) are missing full name or valid gender (Male, Female, or Other).',
        v_comp ->> 'incomplete_member_count'
      );
    end if;

    raise exception '%', v_err_msg
      using errcode = '22023',
            hint = 'INCOMPLETE_HOUSEHOLD',
            detail = v_comp::text;
  end if;

  update public.houses
     set is_approved = true,
         status = 'approved'
   where id = p_house_id
     and status = 'pending'
     and coalesce(is_approved, false) = false
  returning id, mahall_house_number, status, is_approved
       into v_approved_row;

  if not found then
    raise exception 'Household state changed concurrently before approval could complete.'
      using errcode = '40001';
  end if;

  v_comp := v_comp || pg_catalog.jsonb_build_object(
    'household_status', 'approved',
    'is_approved', true
  );

  return pg_catalog.jsonb_build_object(
    'household', pg_catalog.jsonb_build_object(
      'id', v_approved_row.id,
      'mahall_house_number', v_approved_row.mahall_house_number,
      'status', v_approved_row.status,
      'is_approved', coalesce(v_approved_row.is_approved, true)
    ),
    'completeness', v_comp
  );
end;
$$;

revoke all on function public.staff_approve_household(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.staff_approve_household(uuid, uuid)
  to service_role;

-- Tightly controlled, one-time Committee/Admin reconciliation for legacy pending
-- households where expected_member_count IS NULL. Uses global mutation locks,
-- rejects zero-member records and already-set/approved/draft households.
create or replace function public.staff_reconcile_legacy_expected_member_count(
  p_staff_user_id uuid,
  p_house_id uuid,
  p_expected_member_count integer,
  p_expected_details_row_version bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff record;
  v_locks jsonb;
  v_house_status text;
  v_is_approved boolean;
  v_existing public.house_details%rowtype;
  v_actual_members integer := 0;
  v_updated public.house_details%rowtype;
  v_comp jsonb;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null then
    raise exception 'Valid household ID is required' using errcode = '22023';
  end if;

  if p_expected_member_count is null or p_expected_member_count < 1 then
    raise exception 'Explicit expected_member_count of 1 or more is required'
      using errcode = '22023';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
   limit 1;

  if not found or coalesce(v_staff.is_active, false) is false or
     v_staff.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_house_status := coalesce(v_locks ->> 'status', '');
  v_is_approved := coalesce((v_locks ->> 'is_approved')::boolean, false);

  if v_house_status <> 'pending' or v_is_approved then
    raise exception 'One-time expected member count reconciliation is only allowed on pending unapproved households.'
      using errcode = 'P0004';
  end if;

  select hd.*
    into v_existing
    from public.house_details as hd
   where hd.house_id = p_house_id
   limit 1;

  if not found then
    raise exception 'Household details record does not exist yet for this household'
      using errcode = 'P0002';
  end if;

  if v_existing.expected_member_count is not null then
    raise exception 'Expected member count has already been set and cannot be reconciled again.'
      using errcode = 'P0004';
  end if;

  if p_expected_details_row_version is not null and
     v_existing.row_version <> p_expected_details_row_version then
    raise exception 'This household record was modified by someone else. Reload the latest details before reconciling.'
      using errcode = '40001';
  end if;

  select count(*)::integer
    into v_actual_members
    from public.members as m
   where m.house_id = p_house_id;

  v_actual_members := coalesce(v_actual_members, 0);

  if v_actual_members < 1 then
    raise exception 'Cannot reconcile expected member count before at least one family member is registered.'
      using errcode = 'P0004';
  end if;

  if p_expected_member_count < v_actual_members then
    raise exception 'Expected member count (%) cannot be fewer than the % currently registered member(s).',
      p_expected_member_count, v_actual_members
      using errcode = '22023';
  end if;

  update public.house_details
     set expected_member_count = p_expected_member_count
   where id = v_existing.id
     and house_id = p_house_id
     and expected_member_count is null
     and row_version = v_existing.row_version
  returning * into v_updated;

  if not found then
    raise exception 'Household details changed concurrently during reconciliation; reload and verify.'
      using errcode = '40001';
  end if;

  v_comp := public.compute_household_completeness(p_house_id);

  return pg_catalog.jsonb_build_object(
    'details', pg_catalog.jsonb_build_object(
      'id', v_updated.id,
      'house_id', v_updated.house_id,
      'mahall_house_number', v_updated.mahall_house_number,
      'head_name', v_updated.head_name,
      'father_name', v_updated.father_name,
      'father_alive', v_updated.father_alive,
      'house_name', v_updated.house_name,
      'mahall_ward_number', v_updated.mahall_ward_number,
      'locality', v_updated.locality,
      'phone_number', v_updated.phone_number,
      'whatsapp_number', v_updated.whatsapp_number,
      'house_type', v_updated.house_type,
      'ration_card_type', v_updated.ration_card_type,
      'expected_member_count', v_updated.expected_member_count,
      'row_version', v_updated.row_version,
      'updated_at', v_updated.updated_at
    ),
    'household', pg_catalog.jsonb_build_object(
      'id', v_locks ->> 'house_id',
      'mahall_house_number', v_locks ->> 'mahall_house_number',
      'status', v_locks ->> 'status',
      'is_approved', coalesce((v_locks ->> 'is_approved')::boolean, false),
      'mahall_ward_number', v_locks ->> 'mahall_ward_number',
      'locality', v_locks ->> 'locality'
    ),
    'completeness', v_comp
  );
end;
$$;

revoke all on function public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)
  from public, anon, authenticated;
grant execute on function public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)
  to service_role;

-- Atomic, deadlock-free synchronization of global user_phone_identities and
-- houses.phone_number (login phone mirror; does not touch house_details.phone_number).
-- Acquires locks in global order: 771903 per-user -> 2102 canonical house -> houses FOR UPDATE.
create or replace function public.sync_staff_household_phone(
  p_user_id uuid,
  p_new_phone text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_clean_phone text;
  v_house_id uuid;
  v_initial_house_number text;
  v_clean_house_number text;
  v_house_lock bigint;
  v_house_row record;
  v_mapped boolean := false;
  v_identity_phone text;
  v_has_identity boolean := false;
begin
  if p_user_id is null then
    raise exception 'User ID is required' using errcode = '22023';
  end if;

  v_clean_phone := public.normalize_indian_mobile(p_new_phone);
  if v_clean_phone is null then
    raise exception 'Valid 10-digit Indian mobile number is required'
      using errcode = '22023';
  end if;

  -- 1. Acquire per-user identity lock FIRST (global order: 771903 -> 2102 -> houses)
  perform pg_catalog.pg_advisory_xact_lock(771903, pg_catalog.hashtext(p_user_id::text));

  -- 2. Resolve any household linked to this Auth user while holding 771903
  select hu.house_id
    into v_house_id
    from public.household_users as hu
   where hu.user_id = p_user_id
   limit 1;

  if v_house_id is not null then
    select h.mahall_house_number
      into v_initial_house_number
      from public.houses as h
     where h.id = v_house_id;

    if not found then
      raise exception 'Linked household record not found: %', v_house_id
        using errcode = 'P0002';
    end if;

    v_clean_house_number := upper(pg_catalog.btrim(coalesce(v_initial_house_number, '')));
    if pg_catalog.length(v_clean_house_number) > 0 then
      v_house_lock := (2102::bigint << 32) | (pg_catalog.hashtext('house:' || v_clean_house_number)::bigint & 4294967295::bigint);
      perform pg_catalog.pg_advisory_xact_lock(v_house_lock);
    end if;

    select h.id, h.mahall_house_number, h.phone_number
      into v_house_row
      from public.houses as h
     where h.id = v_house_id
       for update;

    if not found then
      raise exception 'Linked household record not found: %', v_house_id
        using errcode = 'P0002';
    end if;

    if upper(pg_catalog.btrim(coalesce(v_house_row.mahall_house_number, ''))) <> v_clean_house_number then
      raise exception 'Canonical house number changed concurrently; please retry.'
        using errcode = '40001';
    end if;

    select exists (
      select 1
        from public.household_users as hu
       where hu.house_id = v_house_id
         and hu.user_id = p_user_id
    ) into v_mapped;

    if not v_mapped then
      v_house_id := null;
    end if;
  end if;

  if exists (
    select 1
      from public.user_phone_identities as upi
     where upi.phone_number = v_clean_phone
       and upi.user_id <> p_user_id
  ) then
    raise exception 'Phone number is already registered to another user identity.'
      using errcode = '23505';
  end if;

  if exists (
    select 1
      from public.houses as h
     where h.phone_number = v_clean_phone
       and (v_house_id is null or h.id <> v_house_id)
  ) then
    raise exception 'Phone number is already registered with another household.'
      using errcode = '23505';
  end if;

  select upi.phone_number
    into v_identity_phone
    from public.user_phone_identities as upi
   where upi.user_id = p_user_id
     for update;
  v_has_identity := found;

  if not v_has_identity then
    insert into public.user_phone_identities (user_id, phone_number, updated_at)
    values (p_user_id, v_clean_phone, now())
    on conflict (user_id) do nothing;

    if not found then
      select upi.phone_number
        into v_identity_phone
        from public.user_phone_identities as upi
       where upi.user_id = p_user_id
         for update;

      if v_identity_phone is distinct from v_clean_phone then
        raise exception 'User phone identity changed concurrently; please retry.'
          using errcode = '40001';
      end if;
    end if;
  elsif v_identity_phone is distinct from v_clean_phone then
    update public.user_phone_identities
       set phone_number = v_clean_phone,
           updated_at = now()
     where user_id = p_user_id;
  end if;

  if v_house_id is not null and v_house_row.phone_number is distinct from v_clean_phone then
    update public.houses
       set phone_number = v_clean_phone
     where id = v_house_id;

    if not found then
      raise exception 'Target household row was not updated'
        using errcode = 'P0002';
    end if;
  end if;

  return pg_catalog.jsonb_build_object(
    'synced', true,
    'user_id', p_user_id,
    'house_id', v_house_id,
    'phone_number', v_clean_phone
  );
end;
$$;

revoke all on function public.sync_staff_household_phone(uuid, text)
  from public, anon, authenticated;
grant execute on function public.sync_staff_household_phone(uuid, text)
  to service_role;

-- ============================================================================
-- 8. Tighten Client DML Privileges While Preserving Owner SELECT & RLS Policies
--    Every client mutation now runs through locked transactional RPCs.
-- ============================================================================
revoke insert, update, delete on table public.houses from public, anon, authenticated;
revoke insert, update, delete on table public.house_details from public, anon, authenticated;
revoke insert, update, delete on table public.members from public, anon, authenticated;

-- Re-assert preserved authenticated SELECT privileges under owner RLS
grant select (id, mahall_house_number, status, mahall_ward_number, locality)
  on table public.houses to authenticated;
grant select on table public.house_details to authenticated;
grant select on table public.members to authenticated;

-- ============================================================================
-- 9. Post-Migration Verification Assertions
-- ============================================================================
do $$
declare
  v_col record;
  v_check_def text;
  v_check_validated boolean;
  v_non_null_expected bigint;
  v_fn_snapshot record;
  v_fn_name text;
  v_pol text;
begin
  -- Postcheck 1: expected_member_count exists as nullable integer with no default and check >= 1
  select
    a.atttypid,
    a.attnotnull,
    a.atthasdef
  into v_col
  from pg_catalog.pg_attribute as a
  where a.attrelid = 'public.house_details'::regclass
    and a.attname = 'expected_member_count'
    and a.attnum > 0
    and not a.attisdropped;

  if not found or
     v_col.atttypid <> 'integer'::regtype or
     v_col.attnotnull is distinct from false or
     v_col.atthasdef is distinct from false then
    raise exception 'Postcondition failed: expected_member_count column definition incorrect';
  end if;

  select pg_catalog.pg_get_constraintdef(c.oid), c.convalidated
    into v_check_def, v_check_validated
    from pg_catalog.pg_constraint as c
   where c.conrelid = 'public.house_details'::regclass
     and c.conname = 'house_details_expected_member_count_positive'
     and c.contype = 'c';

  if v_check_def is null or
     v_check_validated is distinct from true or
     v_check_def !~* 'expected_member_count\s+is\s+null.*expected_member_count\s*>=\s*1' then
    raise exception 'Postcondition failed: house_details_expected_member_count_positive constraint invalid';
  end if;

  -- Postcheck 2: No rows backfilled or row counts modified
  select count(*) filter (where expected_member_count is not null)
    into v_non_null_expected
    from public.house_details;

  if v_non_null_expected > 0 then
    raise exception 'Postcondition failed: existing house_details rows must retain NULL expected_member_count';
  end if;

  if (select count(*) from public.houses) <> pg_catalog.current_setting('mahall_auto.pre_houses_count')::bigint or
     (select count(*) from public.house_details) <> pg_catalog.current_setting('mahall_auto.pre_details_count')::bigint or
     (select count(*) from public.members) <> pg_catalog.current_setting('mahall_auto.pre_members_count')::bigint then
    raise exception 'Postcondition failed: household row counts changed during migration';
  end if;

  -- Postcheck 3: Backup snapshot RPC updated safely
  select p.prosrc, p.prosecdef, p.proconfig
    into v_fn_snapshot
    from pg_catalog.pg_proc as p
   where p.oid = 'public.create_backup_export_snapshot(uuid, integer)'::regprocedure;

  if not found or
     v_fn_snapshot.prosecdef is distinct from true or
     v_fn_snapshot.proconfig is null or
     not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_snapshot.prosrc !~ '''expected_member_count'',\s*hd\.expected_member_count' or
     has_function_privilege('authenticated', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') then
    raise exception 'Postcondition failed: create_backup_export_snapshot verification failed';
  end if;

  -- Postcheck 4: Required SECURITY DEFINER RPCs and strict grants
  foreach v_fn_name in array array[
    'public.autosave_house_details(uuid, bigint, jsonb)',
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
    'public.delete_member_safely(uuid, uuid, bigint)',
    'public.submit_household_for_approval(uuid)',
    'public.get_household_completion_status(uuid)'
  ] loop
    if not has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('public', v_fn_name, 'EXECUTE') or
       has_function_privilege('service_role', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: incorrect EXECUTE privilege on authenticated RPC %', v_fn_name;
    end if;
  end loop;

  foreach v_fn_name in array array[
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.staff_submit_household(uuid, uuid)',
    'public.staff_get_household_completeness(uuid)',
    'public.staff_approve_household(uuid, uuid)',
    'public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)',
    'public.sync_staff_household_phone(uuid, text)'
  ] loop
    if not has_function_privilege('service_role', v_fn_name, 'EXECUTE') or
       has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('public', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: incorrect EXECUTE privilege on service_role RPC %', v_fn_name;
    end if;
  end loop;

  foreach v_fn_name in array array[
    'public.acquire_household_mutation_locks(uuid)',
    'public.compute_household_completeness(uuid)',
    'public.evaluate_and_apply_household_completion(uuid)',
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)'
  ] loop
    if has_function_privilege('public', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('service_role', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: internal helper % must not be externally executable', v_fn_name;
    end if;
  end loop;

  foreach v_fn_name in array array[
    'public.autosave_house_details(uuid, bigint, jsonb)',
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
    'public.delete_member_safely(uuid, uuid, bigint)',
    'public.submit_household_for_approval(uuid)',
    'public.get_household_completion_status(uuid)',
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.staff_submit_household(uuid, uuid)',
    'public.staff_get_household_completeness(uuid)',
    'public.staff_approve_household(uuid, uuid)',
    'public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)',
    'public.sync_staff_household_phone(uuid, text)',
    'public.acquire_household_mutation_locks(uuid)',
    'public.compute_household_completeness(uuid)',
    'public.evaluate_and_apply_household_completion(uuid)',
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)'
  ] loop
    select p.prosrc, p.prosecdef, p.proconfig
      into v_fn_snapshot
      from pg_catalog.pg_proc as p
     where p.oid = v_fn_name::regprocedure;

    if not found or
       v_fn_snapshot.prosecdef is distinct from true or
       v_fn_snapshot.proconfig is null or
       not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) then
      raise exception 'Postcondition failed: function % must be SECURITY DEFINER with search_path = ''''', v_fn_name;
    end if;
  end loop;

  -- Postcheck 5: Direct table DML revoked from authenticated while SELECT & RLS policies preserved
  if has_table_privilege('authenticated', 'public.house_details', 'INSERT') or
     has_table_privilege('authenticated', 'public.house_details', 'UPDATE') or
     has_table_privilege('authenticated', 'public.house_details', 'DELETE') or
     has_table_privilege('authenticated', 'public.members', 'INSERT') or
     has_table_privilege('authenticated', 'public.members', 'UPDATE') or
     has_table_privilege('authenticated', 'public.members', 'DELETE') or
     has_table_privilege('authenticated', 'public.houses', 'UPDATE') or
     not has_table_privilege('authenticated', 'public.house_details', 'SELECT') or
     not has_table_privilege('authenticated', 'public.members', 'SELECT') or
     not has_column_privilege('authenticated', 'public.houses', 'status', 'SELECT') then
    raise exception 'Postcondition failed: authenticated table privileges do not enforce RPC-only writes';
  end if;

  foreach v_pol in array array[
    'house_details_owner_select',
    'house_details_owner_insert',
    'house_details_owner_update'
  ] loop
    if not exists (
      select 1 from pg_catalog.pg_policy
       where polrelid = 'public.house_details'::regclass and polname = v_pol
    ) then
      raise exception 'Postcondition failed: RLS policy % missing on house_details', v_pol;
    end if;
  end loop;

  foreach v_pol in array array[
    'members_owner_select',
    'members_owner_insert',
    'members_owner_update',
    'members_owner_delete'
  ] loop
    if not exists (
      select 1 from pg_catalog.pg_policy
       where polrelid = 'public.members'::regclass and polname = v_pol
    ) then
      raise exception 'Postcondition failed: RLS policy % missing on members', v_pol;
    end if;
  end loop;
end $$;

commit;
