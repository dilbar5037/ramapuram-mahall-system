-- ============================================================================
-- Migration: 20261128213500_autosave_database_foundation.sql
-- Description: Stage 1 Autosave Database Foundation.
--              - Adds updated_at (timestamptz) and monotonic row_version
--                (bigint) tracking with shared metadata trigger on public.houses,
--                public.house_details, and public.members.
--              - Enforces single house_details row per household (house_id NOT
--                NULL + UNIQUE) after verifying live data integrity.
--              - Relaxes partial-draft columns (house_details.head_name,
--                house_name, phone_number; members.full_name) to nullable and
--                hardens members.house_id to NOT NULL while preserving all
--                uniqueness, health, and age constraints/triggers.
--              - Updates submit_household_for_approval(uuid) to validate all
--                household members have non-empty full_name and gender on final
--                submission while keeping draft/pending lifecycle intact.
--
-- Notes:
-- - Local migration only. Do not alter RLS policies, grants, committee_members,
--   user_phone_identities, or resident-entered field values.
-- ============================================================================

begin;

-- ============================================================================
-- 1. Preflight Data Integrity Verification (Fail-Closed Before Constraints)
-- ============================================================================
do $$
declare
  v_null_detail_house_ids bigint;
  v_dup_detail_house_ids bigint;
  v_null_member_house_ids bigint;
  v_orphan_members bigint;
begin
  select count(*)
    into v_null_detail_house_ids
    from public.house_details
   where house_id is null;

  if v_null_detail_house_ids > 0 then
    raise exception 'Preflight failed: % house_details row(s) have NULL house_id',
      v_null_detail_house_ids;
  end if;

  select count(*)
    into v_dup_detail_house_ids
    from (
      select house_id
        from public.house_details
       group by house_id
      having count(*) > 1
    ) as dups;

  if v_dup_detail_house_ids > 0 then
    raise exception 'Preflight failed: % duplicate house_id group(s) exist in public.house_details',
      v_dup_detail_house_ids;
  end if;

  select count(*)
    into v_null_member_house_ids
    from public.members
   where house_id is null;

  if v_null_member_house_ids > 0 then
    raise exception 'Preflight failed: % members row(s) have NULL house_id',
      v_null_member_house_ids;
  end if;

  select count(*)
    into v_orphan_members
    from public.members as m
   where not exists (
     select 1
       from public.houses as h
      where h.id = m.house_id
   );

  if v_orphan_members > 0 then
    raise exception 'Preflight failed: % members row(s) reference missing houses',
      v_orphan_members;
  end if;
end $$;

-- ============================================================================
-- 2. Add updated_at & row_version Tracking (Default Values Only, No Row Updates)
-- ============================================================================
alter table public.houses
  add column if not exists updated_at timestamptz not null default pg_catalog.now(),
  add column if not exists row_version bigint not null default 1;

alter table public.houses
  drop constraint if exists houses_row_version_positive,
  add constraint houses_row_version_positive check (row_version >= 1);

alter table public.house_details
  add column if not exists updated_at timestamptz not null default pg_catalog.now(),
  add column if not exists row_version bigint not null default 1;

alter table public.house_details
  drop constraint if exists house_details_row_version_positive,
  add constraint house_details_row_version_positive check (row_version >= 1);

alter table public.members
  add column if not exists updated_at timestamptz not null default pg_catalog.now(),
  add column if not exists row_version bigint not null default 1;

alter table public.members
  drop constraint if exists members_row_version_positive,
  add constraint members_row_version_positive check (row_version >= 1);

-- ============================================================================
-- 3. Shared Autosave Metadata Trigger Function & Table Triggers
--    Named trg_z_* so validation/integrity triggers execute first.
-- ============================================================================
create or replace function public.touch_autosave_row_metadata()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.updated_at := pg_catalog.now();
    new.row_version := 1;
    return new;
  end if;

  new.updated_at := pg_catalog.now();
  new.row_version := greatest(coalesce(old.row_version, 0), 0) + 1;
  return new;
end;
$$;

revoke all on function public.touch_autosave_row_metadata() from public, anon;
grant execute on function public.touch_autosave_row_metadata() to authenticated, service_role;

drop trigger if exists trg_z_houses_autosave_metadata on public.houses;
create trigger trg_z_houses_autosave_metadata
  before insert or update on public.houses
  for each row
  execute function public.touch_autosave_row_metadata();

drop trigger if exists trg_z_house_details_autosave_metadata on public.house_details;
create trigger trg_z_house_details_autosave_metadata
  before insert or update on public.house_details
  for each row
  execute function public.touch_autosave_row_metadata();

drop trigger if exists trg_z_members_autosave_metadata on public.members;
create trigger trg_z_members_autosave_metadata
  before insert or update on public.members
  for each row
  execute function public.touch_autosave_row_metadata();

-- ============================================================================
-- 4. One house_details Row Per Household & Partial Draft Nullability
-- ============================================================================
alter table public.house_details
  alter column house_id set not null,
  alter column head_name drop not null,
  alter column house_name drop not null,
  alter column phone_number drop not null;

do $$
begin
  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.house_details'::regclass
       and conname = 'house_details_house_id_key'
       and contype = 'u'
  ) then
    alter table public.house_details
      add constraint house_details_house_id_key unique (house_id);
  end if;
end $$;

-- ============================================================================
-- 5. Incomplete Member Draft Support (full_name nullable, house_id NOT NULL)
-- ============================================================================
alter table public.members
  alter column full_name drop not null,
  alter column house_id set not null;

-- ============================================================================
-- 6. Update submit_household_for_approval(uuid)
--    Preserves ownership check, draft-only check, house_details checks,
--    SECURITY DEFINER, and adds member full_name/gender completeness check.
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
  v_user_house_id uuid;
  v_house record;
  v_details record;
  v_member_count bigint;
  v_incomplete_member_count bigint;
begin
  if v_caller_uid is null then
    raise exception 'Unauthorized';
  end if;

  if p_house_id is null then
    raise exception 'Missing house_id';
  end if;

  -- Verify ownership: caller must be mapped to this house in household_users
  select hu.house_id
    into v_user_house_id
    from public.household_users as hu
   where hu.user_id = v_caller_uid;

  if v_user_house_id is null or v_user_house_id <> p_house_id then
    raise exception 'Forbidden: caller is not the registered owner of this household';
  end if;

  -- Lock target house row and verify status: ONLY draft status can be submitted
  select id, status, is_approved, mahall_house_number
    into v_house
    from public.houses
   where id = p_house_id
     for update;

  if not found then
    raise exception 'Household not found: %', p_house_id;
  end if;

  if v_house.status <> 'draft' then
    raise exception 'Household cannot be submitted: current status is "%"', v_house.status;
  end if;

  -- Validate required house details
  select head_name, house_name, phone_number, mahall_ward_number, locality
    into v_details
    from public.house_details
   where house_id = p_house_id
   limit 1;

  if not found then
    raise exception 'Household details must be filled before submission';
  end if;

  if pg_catalog.btrim(coalesce(v_details.head_name, '')) = '' or
     pg_catalog.btrim(coalesce(v_details.house_name, '')) = '' or
     pg_catalog.btrim(coalesce(v_details.phone_number, '')) = '' then
    raise exception 'Head of family name, house name, and phone number are required';
  end if;

  -- Validate family members: at least 1 member record required and all complete
  select count(*)
    into v_member_count
    from public.members
   where house_id = p_house_id;

  if v_member_count = 0 then
    raise exception 'At least one family member record is required before submission';
  end if;

  select count(*)
    into v_incomplete_member_count
    from public.members as m
   where m.house_id = p_house_id
     and (
       pg_catalog.btrim(coalesce(m.full_name, '')) = ''
       or pg_catalog.btrim(coalesce(m.gender, '')) = ''
     );

  if v_incomplete_member_count > 0 then
    raise exception 'All family members must have a valid full name and gender before submission';
  end if;

  -- Transition status to pending
  update public.houses
     set status = 'pending',
         is_approved = false,
         updated_at = pg_catalog.now()
   where id = p_house_id;

  return jsonb_build_object(
    'success', true,
    'house_id', p_house_id,
    'mahall_house_number', v_house.mahall_house_number,
    'status', 'pending',
    'message', 'Household submitted for approval successfully'
  );
end;
$$;

revoke all on function public.submit_household_for_approval(uuid) from public, anon;
grant execute on function public.submit_household_for_approval(uuid) to authenticated, service_role;

-- ============================================================================
-- 7. Verification Assertions
-- ============================================================================
do $$
declare
  v_table text;
  v_trigger_pair record;
begin
  -- Assertion 1: updated_at and row_version exist, have defaults, and are NOT NULL
  foreach v_table in array array['houses', 'house_details', 'members'] loop
    if not exists (
      select 1
        from information_schema.columns
       where table_schema = 'public'
         and table_name = v_table
         and column_name = 'updated_at'
         and data_type = 'timestamp with time zone'
         and is_nullable = 'NO'
         and column_default is not null
    ) then
      raise exception 'Assertion failed: public.%.updated_at missing or incorrect', v_table;
    end if;

    if not exists (
      select 1
        from information_schema.columns
       where table_schema = 'public'
         and table_name = v_table
         and column_name = 'row_version'
         and data_type = 'bigint'
         and is_nullable = 'NO'
         and column_default ~ '^1(::bigint)?$'
    ) then
      raise exception 'Assertion failed: public.%.row_version missing or incorrect', v_table;
    end if;

    if not exists (
      select 1
        from pg_catalog.pg_constraint
       where conrelid = ('public.' || v_table)::regclass
         and conname = v_table || '_row_version_positive'
         and contype = 'c'
    ) then
      raise exception 'Assertion failed: constraint %_row_version_positive missing on public.%', v_table, v_table;
    end if;

    -- Client role must not write metadata columns directly
    if has_column_privilege('authenticated', 'public.' || v_table, 'updated_at', 'INSERT') or
       has_column_privilege('authenticated', 'public.' || v_table, 'updated_at', 'UPDATE') or
       has_column_privilege('authenticated', 'public.' || v_table, 'row_version', 'INSERT') or
       has_column_privilege('authenticated', 'public.' || v_table, 'row_version', 'UPDATE') then
      raise exception 'Assertion failed: authenticated has direct write privilege on metadata columns of public.%', v_table;
    end if;
  end loop;

  -- Assertion 2: house_details single-row uniqueness & partial-draft nullability
  if not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'house_details'
       and column_name = 'house_id'
       and is_nullable = 'NO'
  ) then
    raise exception 'Assertion failed: public.house_details.house_id must be NOT NULL';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.house_details'::regclass
       and conname = 'house_details_house_id_key'
       and contype = 'u'
  ) or not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.house_details'::regclass
       and conname = 'unique_phone_number'
       and contype = 'u'
  ) or not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.house_details'::regclass
       and conname = 'unique_mahall_house_number'
       and contype = 'u'
  ) then
    raise exception 'Assertion failed: expected unique constraints missing on public.house_details';
  end if;

  if exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'house_details'
       and column_name in ('head_name', 'house_name', 'phone_number')
       and is_nullable <> 'YES'
  ) then
    raise exception 'Assertion failed: house_details draft fields must be nullable';
  end if;

  -- Assertion 3: members partial-draft nullability, house_id NOT NULL, and health constraint intact
  if not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'members'
       and column_name = 'full_name'
       and is_nullable = 'YES'
  ) or not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'members'
       and column_name = 'house_id'
       and is_nullable = 'NO'
  ) then
    raise exception 'Assertion failed: public.members nullability assertions failed';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.members'::regclass
       and conname = 'members_other_health_details_required'
       and contype = 'c'
  ) then
    raise exception 'Assertion failed: members_other_health_details_required constraint missing';
  end if;

  -- Assertion 4: Existing and new triggers are present
  for v_trigger_pair in
    select *
      from (
        values
          ('public.houses'::regclass, 'trg_z_houses_autosave_metadata'),
          ('public.house_details'::regclass, 'trg_enforce_house_details_integrity'),
          ('public.house_details'::regclass, 'trg_z_house_details_autosave_metadata'),
          ('public.members'::regclass, 'trg_sync_member_age_from_dob'),
          ('public.members'::regclass, 'trg_z_members_autosave_metadata')
      ) as t(tbl, tgname)
  loop
    if not exists (
      select 1
        from pg_catalog.pg_trigger
       where tgrelid = v_trigger_pair.tbl
         and tgname = v_trigger_pair.tgname
         and not tgisinternal
    ) then
      raise exception 'Assertion failed: trigger % missing on %', v_trigger_pair.tgname, v_trigger_pair.tbl;
    end if;
  end loop;

  -- Assertion 5: submit_household_for_approval permissions & SECURITY DEFINER intact
  if not exists (
    select 1
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'submit_household_for_approval'
       and p.prosecdef = true
  ) or not has_function_privilege('authenticated', 'public.submit_household_for_approval(uuid)', 'EXECUTE')
    or has_function_privilege('anon', 'public.submit_household_for_approval(uuid)', 'EXECUTE') then
    raise exception 'Assertion failed: submit_household_for_approval security properties incorrect';
  end if;

  -- Assertion 6: Restricted tables and houses UPDATE lock remain unchanged
  if has_table_privilege('authenticated', 'public.houses', 'UPDATE') or
     has_table_privilege('anon', 'public.houses', 'SELECT') or
     has_table_privilege('anon', 'public.house_details', 'SELECT') or
     has_table_privilege('anon', 'public.members', 'SELECT') or
     has_table_privilege('authenticated', 'public.committee_members', 'SELECT') or
     has_table_privilege('authenticated', 'public.user_phone_identities', 'SELECT') then
    raise exception 'Assertion failed: unexpected role privilege drift detected';
  end if;
end $$;

commit;
