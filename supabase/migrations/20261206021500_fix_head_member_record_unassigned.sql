-- ============================================================================
-- Migration: 20261206021500_fix_head_member_record_unassigned.sql
-- Description: Eliminates SQLSTATE 55000 ("record is not assigned yet") when
--              saving or inspecting completion status for households without
--              a relation='Head' member (or before house_details exists).
--
-- Root Cause Fixed:
-- - PostgreSQL PL/pgSQL evaluates compound SQL expressions (AND/OR, CASE, and
--   jsonb_build_object argument lists) as single SQL plans and resolves fields
--   of untyped RECORD variables before boolean/CASE short-circuiting runs.
-- - Replacing untyped RECORD variables (v_head_member, v_hd, etc.) with
--   explicitly typed scalar / %rowtype variables guarantees deterministic NULL
--   values when SELECT INTO finds 0 rows.
--
-- Functions Updated (signatures, security settings, and logic preserved):
-- 1. public.compute_household_completeness(uuid)
-- 2. public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)
-- 3. public.autosave_member(uuid, uuid, boolean, bigint, jsonb)
-- 4. public.staff_save_house_details(uuid, uuid, bigint, jsonb)
-- 5. public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- Acquire locks in consistent parent-to-child order before function updates
lock table public.houses in access exclusive mode;
lock table public.house_details in access exclusive mode;
lock table public.members in access exclusive mode;

-- ============================================================================
-- 1. Preflight Verification & Baseline Snapshots
-- ============================================================================
do $$
declare
  v_houses_count bigint;
  v_details_count bigint;
  v_members_count bigint;
  v_non_null_expected_count bigint;
  v_head_rows_count bigint;
  v_houses_owner oid;
  v_details_owner oid;
  v_members_owner oid;
  v_baseline_owner oid;
  v_fn_name text;
  v_fn_snapshot record;
begin
  select c.relowner
    into v_houses_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.houses'::regclass
     and c.relrowsecurity = true;
  select c.relowner
    into v_details_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.house_details'::regclass
     and c.relrowsecurity = true;
  select c.relowner
    into v_members_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.members'::regclass
     and c.relrowsecurity = true;

  if v_houses_owner is null or v_details_owner is null or v_members_owner is null then
    raise exception 'Preflight failed: core household tables missing or RLS disabled';
  end if;

  if v_houses_owner <> v_details_owner or v_houses_owner <> v_members_owner then
    raise exception 'Preflight failed: inconsistent table ownership across household tables';
  end if;

  v_baseline_owner := v_houses_owner;

  foreach v_fn_name in array array[
    'public.compute_household_completeness(uuid)',
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)',
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
    'public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)',
    'public.autosave_house_details(uuid, bigint, jsonb)',
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.get_household_completion_status(uuid)',
    'public.staff_get_household_completeness(uuid)'
  ] loop
    select p.prosecdef, p.proconfig, p.proowner
      into v_fn_snapshot
      from pg_catalog.pg_proc as p
     where p.oid = v_fn_name::regprocedure;

    if not found then
      raise exception 'Preflight failed: function % is missing', v_fn_name;
    end if;

    if v_fn_snapshot.prosecdef is distinct from true or
       v_fn_snapshot.proconfig is null or
       not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) or
       v_fn_snapshot.proowner <> v_baseline_owner or
       not pg_catalog.pg_has_role(v_fn_snapshot.proowner, 'MEMBER') then
      raise exception 'Preflight failed: function % has unexpected owner/security settings', v_fn_name;
    end if;
  end loop;

  select count(*) into v_houses_count from public.houses;
  select count(*) into v_details_count from public.house_details;
  select count(*) into v_members_count from public.members;
  select count(*) filter (where expected_member_count is not null)
    into v_non_null_expected_count
    from public.house_details;
  select count(*)
    into v_head_rows_count
    from public.members as m
   where m.relation is not null
     and lower(pg_catalog.btrim(m.relation)) = 'head';

  perform pg_catalog.set_config('mahall_record_fix.pre_houses_count', v_houses_count::text, true);
  perform pg_catalog.set_config('mahall_record_fix.pre_details_count', v_details_count::text, true);
  perform pg_catalog.set_config('mahall_record_fix.pre_members_count', v_members_count::text, true);
  perform pg_catalog.set_config('mahall_record_fix.pre_non_null_expected', v_non_null_expected_count::text, true);
  perform pg_catalog.set_config('mahall_record_fix.pre_head_rows_count', v_head_rows_count::text, true);
  perform pg_catalog.set_config('mahall_record_fix.pre_owner', v_baseline_owner::text, true);
end $$;

-- ============================================================================
-- 2. Fix compute_household_completeness(uuid)
-- ============================================================================
create or replace function public.compute_household_completeness(
  p_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_house public.houses%rowtype;
  v_details public.house_details%rowtype;
  v_has_details boolean := false;
  v_head_name text := null;
  v_has_head_name boolean := false;
  v_has_house_name boolean := false;
  v_has_valid_phone boolean := false;
  v_expected_count integer := null;
  v_has_expected_count boolean := false;
  v_actual_count integer := 0;
  v_incomplete_members integer := 0;
  v_head_member_count integer := 0;
  v_head_member_id uuid := null;
  v_head_member_full_name text := null;
  v_head_member_gender text := null;
  v_has_head_member boolean := false;
  v_head_member_valid boolean := false;
  v_head_name_matches boolean := false;
  v_has_at_least_one_member boolean := false;
  v_all_members_entered boolean := false;
  v_members_valid boolean := false;
  v_household_complete boolean := false;
  v_is_complete boolean := false;
  v_missing_fields text[] := array[]::text[];
begin
  select h.id, h.status, h.is_approved
    into v_house.id, v_house.status, v_house.is_approved
    from public.houses as h
   where h.id = p_house_id;

  if not found then
    raise exception 'Household not found: %', p_house_id
      using errcode = 'P0002';
  end if;

  select hd.id, hd.head_name, hd.house_name, hd.phone_number, hd.expected_member_count
    into v_details.id, v_details.head_name, v_details.house_name, v_details.phone_number, v_details.expected_member_count
    from public.house_details as hd
   where hd.house_id = p_house_id
   limit 1;

  v_has_details := found;

  if v_has_details then
    v_head_name := nullif(pg_catalog.btrim(coalesce(v_details.head_name, '')), '');
    v_has_head_name := v_head_name is not null;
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
    )::integer,
    count(*) filter (
      where m.relation is not null
        and lower(pg_catalog.btrim(m.relation)) = 'head'
    )::integer
  into v_actual_count, v_incomplete_members, v_head_member_count
  from public.members as m
  where m.house_id = p_house_id;

  v_actual_count := coalesce(v_actual_count, 0);
  v_incomplete_members := coalesce(v_incomplete_members, 0);
  v_head_member_count := coalesce(v_head_member_count, 0);
  v_has_head_member := v_head_member_count = 1;

  if v_has_head_member then
    select m.id, m.full_name, m.gender
      into v_head_member_id, v_head_member_full_name, v_head_member_gender
      from public.members as m
     where m.house_id = p_house_id
       and m.relation is not null
       and lower(pg_catalog.btrim(m.relation)) = 'head'
     limit 1;

    v_head_member_valid :=
      pg_catalog.length(pg_catalog.btrim(coalesce(v_head_member_full_name, ''))) > 0
      and v_head_member_gender in ('Male', 'Female', 'Other');

    v_head_name_matches :=
      v_has_head_name
      and v_head_member_valid
      and v_head_name = pg_catalog.btrim(coalesce(v_head_member_full_name, ''));
  else
    v_head_member_valid := false;
    v_head_name_matches := false;
  end if;

  v_household_complete :=
    v_has_head_name and v_has_house_name and v_has_valid_phone and v_has_expected_count;
  v_has_at_least_one_member := v_actual_count >= 1;
  v_all_members_entered :=
    v_has_expected_count and v_has_at_least_one_member and v_actual_count = v_expected_count;
  v_members_valid := v_has_at_least_one_member and v_incomplete_members = 0;
  v_is_complete :=
    v_household_complete
    and v_has_head_member
    and v_head_member_valid
    and v_head_name_matches
    and v_all_members_entered
    and v_members_valid;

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
  if not v_has_head_member then
    v_missing_fields := array_append(v_missing_fields, 'head_member');
  elsif not v_head_member_valid then
    v_missing_fields := array_append(v_missing_fields, 'head_member_details');
  elsif not v_head_name_matches then
    v_missing_fields := array_append(v_missing_fields, 'head_name_sync');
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
    'house_details_head_name', v_head_name,
    'has_house_name', v_has_house_name,
    'has_valid_phone', v_has_valid_phone,
    'has_expected_member_count', v_has_expected_count,
    'expected_member_count', v_expected_count,
    'actual_member_count', v_actual_count,
    'head_member_count', v_head_member_count,
    'has_head_member', v_has_head_member,
    'head_member_valid', v_head_member_valid,
    'head_name_matches', v_head_name_matches,
    'head_member_id', case when v_has_head_member then v_head_member_id else null end,
    'head_member_name', case when v_has_head_member then v_head_member_full_name else null end,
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

-- ============================================================================
-- 3. Fix apply_house_details_mutation(...)
-- ============================================================================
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
  v_existing public.house_details%rowtype;
  v_has_existing boolean := false;
  v_key text;
  v_val jsonb;
  v_str text;
  v_digits text;
  v_expected_bigint bigint;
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
  v_head_member_id uuid := null;
  v_head_member_full_name text := null;
  v_has_head_member boolean := false;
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

  select m.id, m.full_name
    into v_head_member_id, v_head_member_full_name
    from public.members as m
   where m.house_id = p_house_id
     and m.relation is not null
     and lower(pg_catalog.btrim(m.relation)) = 'head'
   limit 1;
  v_has_head_member := found;

  v_official_ward := nullif(pg_catalog.btrim(coalesce(p_official_ward, '')), '');
  v_official_locality := nullif(pg_catalog.btrim(coalesce(p_official_locality, '')), '');

  if not v_has_existing then
    v_ward_number := v_official_ward;
    v_locality := v_official_locality;
    if v_has_head_member and not (p_updates ? 'head_name') then
      v_head_name := nullif(pg_catalog.btrim(coalesce(v_head_member_full_name, '')), '');
    end if;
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
    if v_has_head_member and v_head_name is null then
      raise exception 'Head name cannot be left blank once a Household Head member is registered.'
        using errcode = '22023';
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
    v_val := p_updates -> 'expected_member_count';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      if not v_is_draft then
        raise exception 'Expected member count cannot be cleared once submitted or approved'
          using errcode = '22023';
      end if;
      v_expected_member_count := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'number'
      and (v_val #>> '{}') ~ '^[0-9]+$' then
      if pg_catalog.length(v_val #>> '{}') > 10 then
        raise exception 'Expected member count must be a whole number from 1 to 2147483647'
          using errcode = '22023';
      end if;
      v_expected_bigint := (v_val #>> '{}')::bigint;
      if v_expected_bigint < 1 or v_expected_bigint > 2147483647 then
        raise exception 'Expected member count must be a whole number from 1 to 2147483647'
          using errcode = '22023';
      end if;
      v_expected_member_count := v_expected_bigint::integer;
    else
      raise exception 'Expected member count must be a whole number from 1 to 2147483647'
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

  -- Post-submission / approved core integrity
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

  -- Synchronize designated Head member full_name transactionally when head_name updated
  if v_has_head_member and (p_updates ? 'head_name') and
     pg_catalog.btrim(coalesce(v_head_member_full_name, '')) is distinct from v_saved.head_name then
    update public.members
       set full_name = v_saved.head_name
     where id = v_head_member_id
       and house_id = p_house_id;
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
-- 4. Fix autosave_member(...) unassigned v_hd record handling
-- ============================================================================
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
  v_existing_head_id uuid := null;
  v_hd_id uuid := null;
  v_hd_head_name text := null;
  v_has_hd boolean := false;
  v_was_head boolean := false;
  v_will_be_head boolean := false;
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

  select m.id
    into v_existing_head_id
    from public.members as m
   where m.house_id = p_house_id
     and m.relation is not null
     and lower(pg_catalog.btrim(m.relation)) = 'head'
   limit 1;

  select hd.id, hd.head_name
    into v_hd_id, v_hd_head_name
    from public.house_details as hd
   where hd.house_id = p_house_id
   limit 1;
  v_has_hd := found;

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

    v_was_head :=
      v_existing.relation is not null
      and lower(pg_catalog.btrim(v_existing.relation)) = 'head';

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
        if v_dob > (pg_catalog.timezone('Asia/Kolkata', pg_catalog.now()))::date then
          raise exception 'Date of birth cannot be in the future' using errcode = '22023';
        end if;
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
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'string') then
      raise exception 'relation must be a string or null' using errcode = '22023';
    end if;
    v_relation := case
      when pg_catalog.jsonb_typeof(v_val) = 'null' then null
      when pg_catalog.jsonb_typeof(v_val) = 'string' then nullif(pg_catalog.btrim(v_val #>> '{}'), '')
      else null
    end;
    if v_relation is not null and pg_catalog.length(v_relation) > 100 then
      raise exception 'Relation must not exceed 100 characters' using errcode = '22023';
    end if;
    if v_relation is not null and lower(v_relation) = 'head' then
      v_relation := 'Head';
    end if;
  end if;

  v_will_be_head :=
    v_relation is not null
    and lower(pg_catalog.btrim(v_relation)) = 'head';

  -- Enforce Head immutability, uniqueness, and Approved protection
  if p_is_update then
    if v_was_head and not v_will_be_head then
      raise exception 'Household Head designation cannot be removed or reassigned here.'
        using errcode = 'P0004';
    end if;
    if not v_was_head and v_will_be_head then
      if not v_is_draft then
        raise exception 'Existing member relationship cannot be changed to Head after submission.'
          using errcode = 'P0004';
      end if;
      if nullif(pg_catalog.btrim(coalesce(v_existing.relation, '')), '') is not null then
        raise exception 'Existing family member relationship (%) cannot be converted to Household Head.',
          v_existing.relation
          using errcode = 'P0004';
      end if;
      if v_existing_head_id is not null and v_existing_head_id <> p_member_id then
        raise exception 'A Household Head record already exists for this household.'
          using errcode = '23505';
      end if;
    end if;
  else
    if v_will_be_head then
      if v_house_status = 'approved' then
        raise exception 'Adding a Household Head to an approved household must be performed by an authorized staff member.'
          using errcode = 'P0004';
      end if;
      if v_existing_head_id is not null then
        raise exception 'A Household Head record already exists for this household.'
          using errcode = '23505';
      end if;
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

  -- Prevent Head full_name from clearing an existing non-blank house_details.head_name
  if v_will_be_head and pg_catalog.length(pg_catalog.btrim(coalesce(v_full_name, ''))) = 0 then
    if v_has_hd and pg_catalog.length(pg_catalog.btrim(coalesce(v_hd_head_name, ''))) > 0 then
      raise exception 'Household Head full name is required while House Details has a head name.'
        using errcode = '22023';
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

  -- Transactionally synchronize house_details.head_name when the saved row is the Head
  if v_saved.relation is not null and lower(pg_catalog.btrim(v_saved.relation)) = 'head' then
    if not v_has_hd then
      if pg_catalog.length(pg_catalog.btrim(coalesce(v_saved.full_name, ''))) > 0 then
        insert into public.house_details (
          house_id,
          mahall_house_number,
          mahall_ward_number,
          locality,
          head_name
        )
        values (
          p_house_id,
          v_locks ->> 'mahall_house_number',
          nullif(v_locks ->> 'mahall_ward_number', ''),
          nullif(v_locks ->> 'locality', ''),
          v_saved.full_name
        )
        returning row_version into v_details_row_version;
      end if;
    elsif pg_catalog.btrim(coalesce(v_hd_head_name, '')) is distinct from
          pg_catalog.btrim(coalesce(v_saved.full_name, '')) then
      update public.house_details
         set head_name = v_saved.full_name
       where id = v_hd_id
         and house_id = p_house_id
      returning row_version into v_details_row_version;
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
      'relation', v_saved.relation,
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

-- ============================================================================
-- 5. Fix staff_save_house_details(...) unassigned v_staff/v_house_row records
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
  v_staff_id uuid := null;
  v_staff_role text := null;
  v_staff_is_active boolean := null;
  v_locks jsonb;
  v_house_status text;
  v_details_json jsonb;
  v_eval jsonb;
  v_house_row public.houses%rowtype;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  -- Lock the acting staff member's committee_members row FOR SHARE before
  -- acquiring any household mutation locks.
  -- Locks acquired by this function: committee_members (actor FOR SHARE) ->
  --   acquire_household_mutation_locks(p_house_id) (771903 -> 2102 -> houses ->
  --   house_details -> members). Does NOT acquire advisory lock (771902, 1)
  --   or lock public.approvals. Compatible without cycles with concurrent
  --   removal/deactivation RPCs (which acquire (771902, 1) -> committee_members
  --   -> [771903 target user] -> [approvals FOR UPDATE]).
  select cm.id, cm.role, cm.is_active
    into v_staff_id, v_staff_role, v_staff_is_active
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

  if not found then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  if coalesce(v_staff_is_active, false) is false or
     v_staff_role not in ('admin', 'committee') then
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
    into v_house_row.id, v_house_row.mahall_house_number, v_house_row.status,
         v_house_row.is_approved, v_house_row.mahall_ward_number, v_house_row.locality
    from public.houses as h
   where h.id = p_house_id;

  if not found then
    raise exception 'Household not found: %', p_house_id
      using errcode = 'P0002';
  end if;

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

-- ============================================================================
-- 6. Fix staff_reconcile_legacy_expected_member_count(...) scalars & checks
-- ============================================================================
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
  v_staff_id uuid := null;
  v_staff_role text := null;
  v_staff_is_active boolean := null;
  v_locks jsonb;
  v_house_status text;
  v_is_approved boolean;
  v_existing public.house_details%rowtype;
  v_actual_members integer := 0;
  v_head_count integer := 0;
  v_incomplete_members integer := 0;
  v_head_member_full_name text := null;
  v_head_member_gender text := null;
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
    raise exception 'Explicit expected_member_count of 1 or more (from 1 to 2147483647) is required'
      using errcode = '22023';
  end if;

  if p_expected_details_row_version is null or p_expected_details_row_version < 1 then
    raise exception 'Valid integer expected_details_row_version is required'
      using errcode = '22023';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_staff_id, v_staff_role, v_staff_is_active
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

  if not found then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  if coalesce(v_staff_is_active, false) is false or
     v_staff_role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_house_status := coalesce(v_locks ->> 'status', '');
  v_is_approved := coalesce((v_locks ->> 'is_approved')::boolean, false);

  if not (
    (v_house_status = 'pending' and not v_is_approved) or
    (v_house_status = 'approved' and v_is_approved)
  ) then
    raise exception 'One-time expected member count reconciliation is only allowed on pending or approved legacy households.'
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

  if v_existing.row_version is distinct from p_expected_details_row_version then
    raise exception 'This household record was modified by someone else. Reload the latest details before reconciling.'
      using errcode = '40001';
  end if;

  select
    count(*)::integer,
    count(*) filter (
      where m.relation is not null
        and lower(pg_catalog.btrim(m.relation)) = 'head'
    )::integer,
    count(*) filter (
      where pg_catalog.length(pg_catalog.btrim(coalesce(m.full_name, ''))) = 0
         or m.gender is null
         or m.gender not in ('Male', 'Female', 'Other')
    )::integer
  into v_actual_members, v_head_count, v_incomplete_members
  from public.members as m
  where m.house_id = p_house_id;

  v_actual_members := coalesce(v_actual_members, 0);
  v_head_count := coalesce(v_head_count, 0);
  v_incomplete_members := coalesce(v_incomplete_members, 0);

  if v_actual_members < 1 or v_head_count < 1 then
    raise exception 'Cannot reconcile expected member count until the Household Head member record (Relation = Head) is registered.'
      using errcode = 'P0004';
  end if;

  if v_head_count > 1 then
    raise exception 'Household has duplicate Household Head records that must be resolved before reconciliation.'
      using errcode = 'P0004';
  end if;

  if v_incomplete_members > 0 then
    raise exception 'Complete Full Name and Gender for all % incomplete member record(s) before reconciling expected member count.',
      v_incomplete_members
      using errcode = 'P0004';
  end if;

  select m.full_name, m.gender
    into v_head_member_full_name, v_head_member_gender
    from public.members as m
   where m.house_id = p_house_id
     and m.relation is not null
     and lower(pg_catalog.btrim(m.relation)) = 'head'
   limit 1;

  if pg_catalog.length(pg_catalog.btrim(coalesce(v_head_member_full_name, ''))) = 0 or
     v_head_member_gender is null or
     v_head_member_gender not in ('Male', 'Female', 'Other') then
    raise exception 'Complete the Household Head member record (Full Name and Gender) before reconciling expected member count.'
      using errcode = 'P0004';
  end if;

  if pg_catalog.btrim(coalesce(v_existing.head_name, '')) is distinct from
     pg_catalog.btrim(coalesce(v_head_member_full_name, '')) then
    raise exception 'Household Head Name in House Details must match the Household Head member full name before reconciliation.'
      using errcode = 'P0004';
  end if;

  if p_expected_member_count < v_actual_members then
    raise exception 'Expected member count (%) cannot be fewer than the % currently registered member(s) (including the Household Head).',
      p_expected_member_count, v_actual_members
      using errcode = '22023';
  end if;

  if p_expected_member_count > v_actual_members then
    raise exception 'Expected member count (%) exceeds the % currently registered member(s): % member record(s) are still missing. Add the missing family member records first before reconciling expected member count.',
      p_expected_member_count, v_actual_members, (p_expected_member_count - v_actual_members)
      using errcode = '22023';
  end if;

  update public.house_details
     set expected_member_count = p_expected_member_count
   where id = v_existing.id
     and house_id = p_house_id
     and expected_member_count is null
     and row_version = p_expected_details_row_version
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

-- ============================================================================
-- 7. Postcondition Verification
-- ============================================================================
do $$
declare
  v_fn_name text;
  v_fn_snapshot record;
  v_unsafe_count bigint;
  v_apply_src text;
begin
  if (select count(*) from public.houses) <> pg_catalog.current_setting('mahall_record_fix.pre_houses_count')::bigint or
     (select count(*) from public.house_details) <> pg_catalog.current_setting('mahall_record_fix.pre_details_count')::bigint or
     (select count(*) from public.members) <> pg_catalog.current_setting('mahall_record_fix.pre_members_count')::bigint or
     (select count(*) filter (where expected_member_count is not null) from public.house_details) <>
       pg_catalog.current_setting('mahall_record_fix.pre_non_null_expected')::bigint or
     (select count(*) from public.members as m where m.relation is not null and lower(pg_catalog.btrim(m.relation)) = 'head') <>
       pg_catalog.current_setting('mahall_record_fix.pre_head_rows_count')::bigint then
    raise exception 'Postcondition failed: existing household data changed unexpectedly during migration';
  end if;

  foreach v_fn_name in array array[
    'public.compute_household_completeness(uuid)',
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
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
    'public.autosave_house_details(uuid, bigint, jsonb)',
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
    'public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)',
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.staff_get_household_completeness(uuid)'
  ] loop
    if not has_function_privilege('service_role', v_fn_name, 'EXECUTE') or
       has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('public', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: incorrect EXECUTE privilege on service_role RPC %', v_fn_name;
    end if;
  end loop;

  foreach v_fn_name in array array[
    'public.compute_household_completeness(uuid)',
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)',
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
    'public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)',
    'public.autosave_house_details(uuid, bigint, jsonb)',
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.get_household_completion_status(uuid)',
    'public.staff_get_household_completeness(uuid)'
  ] loop
    select p.prosecdef, p.proconfig, p.proowner, p.prosrc
      into v_fn_snapshot
      from pg_catalog.pg_proc as p
     where p.oid = v_fn_name::regprocedure;

    if not found then
      raise exception 'Postcondition failed: function % is missing', v_fn_name;
    end if;

    if v_fn_snapshot.prosecdef is distinct from true or
       v_fn_snapshot.proconfig is null or
       not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) or
       v_fn_snapshot.proowner::text <> pg_catalog.current_setting('mahall_record_fix.pre_owner') or
       not pg_catalog.pg_has_role(v_fn_snapshot.proowner, 'MEMBER') then
      raise exception 'Postcondition failed: function % ownership, SECURITY DEFINER, or search_path drifted', v_fn_name;
    end if;
  end loop;

  -- Confirm zero unsafe v_head_member RECORD references anywhere in schema public
  select count(*)
    into v_unsafe_count
    from pg_catalog.pg_proc as p
    join pg_catalog.pg_namespace as n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and (
       p.prosrc ~* '\yv_head_member\s+record\y' or
       p.prosrc ~* '\yv_head_member\.[a-z0-9_]+\y'
     );

  if v_unsafe_count > 0 then
    raise exception 'Postcondition failed: % public function(s) still contain unsafe v_head_member RECORD references', v_unsafe_count;
  end if;

  -- Confirm autosave_member uses typed scalar v_hd_id/v_hd_head_name instead of v_hd record
  select p.prosrc
    into v_apply_src
    from pg_catalog.pg_proc as p
   where p.oid = 'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)'::regprocedure;
  if v_apply_src ~* '\yv_hd\s+record\y' or
     v_apply_src ~* '\yv_hd\.[a-z0-9_]+\y' or
     v_apply_src !~* '\yv_hd_id\s+uuid\y' or
     v_apply_src !~* '\yv_hd_head_name\s+text\y' then
    raise exception 'Postcondition failed: autosave_member still contains unsafe v_hd RECORD references';
  end if;

  -- Confirm compute_household_completeness uses typed scalar Head variables
  select p.prosrc
    into v_apply_src
    from pg_catalog.pg_proc as p
   where p.oid = 'public.compute_household_completeness(uuid)'::regprocedure;
  if v_apply_src !~* '\yv_head_member_id\s+uuid\y' or
     v_apply_src !~* '\yv_head_member_full_name\s+text\y' or
     v_apply_src !~* '\yv_head_member_gender\s+text\y' then
    raise exception 'Postcondition failed: compute_household_completeness missing typed scalar Head variables';
  end if;

  -- Confirm apply_house_details_mutation uses scalar Head variables and keeps count editability rules
  select p.prosrc
    into v_apply_src
    from pg_catalog.pg_proc as p
   where p.oid = 'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)'::regprocedure;
  if v_apply_src !~* '\yv_head_member_id\s+uuid\y' or
     v_apply_src !~* '\yv_head_member_full_name\s+text\y' or
     v_apply_src !~* 'Expected member count cannot be cleared once submitted or approved' or
     v_apply_src ~* 'Expected member count cannot be set or changed directly after submission or approval' then
    raise exception 'Postcondition failed: apply_house_details_mutation missing scalar Head variables or expected_member_count protections';
  end if;

  -- Confirm staff_save_house_details and staff_reconcile_legacy_expected_member_count
  -- separate IF NOT FOUND cleanly before checking typed staff scalar fields
  foreach v_fn_name in array array[
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)'
  ] loop
    select p.prosrc
      into v_apply_src
      from pg_catalog.pg_proc as p
     where p.oid = v_fn_name::regprocedure;

    if v_apply_src ~* '\yv_staff\s+record\y' or
       v_apply_src ~* '\yv_staff\.[a-z0-9_]+\y' or
       v_apply_src ~* '\yv_house_row\s+record\y' or
       v_apply_src ~* 'if\s+not\s+found\s+or\s+' or
       v_apply_src !~* '\yv_staff_id\s+uuid\y' or
       v_apply_src !~* '\yv_staff_role\s+text\y' or
       v_apply_src !~* '\yv_staff_is_active\s+boolean\y' or
       v_apply_src !~* 'for\s+share' or
       v_apply_src !~* 'Forbidden:\s*active Admin or Committee account required' then
      raise exception 'Postcondition failed: % has unsafe staff RECORD handling or missing FOR SHARE / auth checks', v_fn_name;
    end if;
  end loop;
end $$;

commit;
