-- ============================================================================
-- Migration: 20261211120000_unlock_house_ward_and_locality_edits.sql
-- Description:
--   1. Updates public.apply_house_details_mutation(...) so Mahall Ward Number
--      and Locality can be edited cleanly across draft, pending, and approved
--      households without raising P0004 official ward/locality locks or stale
--      mismatch errors, while keeping houses.(mahall_ward_number, locality)
--      synchronized with house_details and preserving SECURITY DEFINER,
--      search_path = '', row_version concurrency, locks, and format checks.
--   2. Updates public.apply_member_update_internal(...) so stale ward/locality
--      differences between houses and house_details never block Head full_name
--      synchronization.
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- ============================================================================
-- 1. Preflight Verification & Baseline Snapshots
-- ============================================================================
do $preconditions$
declare
  v_houses_count bigint;
  v_details_count bigint;
  v_members_count bigint;
  v_owner_oid oid;
  v_fn_name text;
  v_proc record;
begin
  if pg_catalog.to_regclass('public.houses') is null or
     pg_catalog.to_regclass('public.house_details') is null or
     pg_catalog.to_regclass('public.members') is null then
    raise exception 'Preflight failed: required household table is missing';
  end if;

  foreach v_fn_name in array array[
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)',
    'public.autosave_house_details(uuid, bigint, jsonb)',
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.apply_member_update_internal(uuid, uuid, bigint, jsonb, jsonb, boolean)',
    'public.enforce_house_details_integrity()'
  ] loop
    select p.prosecdef, p.proconfig
      into v_proc
      from pg_catalog.pg_proc as p
     where p.oid = pg_catalog.to_regprocedure(v_fn_name);

    if not found or
       v_proc.prosecdef is distinct from true or
       v_proc.proconfig is null or
       not (v_proc.proconfig @> array['search_path=""']::text[]) then
      raise exception 'Preflight failed: prerequisite function % missing or insecure', v_fn_name;
    end if;
  end loop;

  if not exists (
    select 1
      from pg_catalog.pg_trigger as t
     where t.tgrelid = 'public.house_details'::regclass
       and t.tgname = 'trg_enforce_house_details_integrity'
       and not t.tgisinternal
       and t.tgenabled = 'O'
  ) or not exists (
    select 1
      from pg_catalog.pg_trigger as t
     where t.tgrelid = 'public.houses'::regclass
       and t.tgname = 'trg_z_houses_autosave_metadata'
       and not t.tgisinternal
       and t.tgenabled = 'O'
  ) or not exists (
    select 1
      from pg_catalog.pg_trigger as t
     where t.tgrelid = 'public.house_details'::regclass
       and t.tgname = 'trg_z_house_details_autosave_metadata'
       and not t.tgisinternal
       and t.tgenabled = 'O'
  ) then
    raise exception 'Preflight failed: required houses/house_details trigger missing or disabled';
  end if;

  select p.proowner
    into v_owner_oid
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.autosave_house_details(uuid, bigint, jsonb)');

  if v_owner_oid is null then
    raise exception 'Preflight failed: autosave_house_details owner missing';
  end if;

  select count(*) into v_houses_count from public.houses;
  select count(*) into v_details_count from public.house_details;
  select count(*) into v_members_count from public.members;

  perform pg_catalog.set_config('mahall_ward_unlock.pre_owner_oid', v_owner_oid::text, true);
  perform pg_catalog.set_config('mahall_ward_unlock.pre_houses_count', v_houses_count::text, true);
  perform pg_catalog.set_config('mahall_ward_unlock.pre_details_count', v_details_count::text, true);
  perform pg_catalog.set_config('mahall_ward_unlock.pre_members_count', v_members_count::text, true);
end;
$preconditions$;

-- ============================================================================
-- 2. Update apply_house_details_mutation(...) to allow ward/locality edits
--    and keep public.houses synchronized with public.house_details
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

  -- Preserve existing houses ward/locality if house_details had null while unchanged;
  -- otherwise validate ward/locality pairing when either field is changed.
  if not v_ward_changed and v_ward_number is null and v_official_ward is not null then
    v_ward_number := v_official_ward;
  end if;
  if not v_locality_changed and v_locality is null and v_official_locality is not null then
    v_locality := v_official_locality;
  end if;

  -- Validate ward/locality compatibility when either changed (skip only when locality
  -- stays equal to an already-stored legacy value with no ward change).
  if v_locality_changed and v_locality is not null then
    if v_ward_number is null or
       not public.is_valid_mahall_ward_locality(v_ward_number, v_locality) then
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

  -- Synchronize public.houses ward/locality BEFORE writing public.house_details so
  -- trg_enforce_house_details_integrity sees the new authoritative values.
  if v_ward_changed or
     v_locality_changed or
     (v_ward_number is distinct from v_official_ward) or
     (v_locality is distinct from v_official_locality) then
    update public.houses as h
       set mahall_ward_number = v_ward_number,
           locality = v_locality
     where h.id = p_house_id
       and (
         h.mahall_ward_number is distinct from v_ward_number or
         h.locality is distinct from v_locality
       );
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
-- 3. Update apply_member_update_internal(...) so stale ward/locality
--    differences never block head_name synchronization
-- ============================================================================
create or replace function public.apply_member_update_internal(
  p_house_id uuid,
  p_member_id uuid,
  p_expected_row_version bigint,
  p_updates jsonb,
  p_locks jsonb,
  p_require_other_health_details boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_house_status text := coalesce(p_locks ->> 'status', '');
  v_is_draft boolean := (v_house_status = 'draft');
  v_key text;
  v_val jsonb;
  v_str text;
  v_existing public.members%rowtype;
  v_other_head_id uuid := null;
  v_other_hea_id uuid := null;
  v_hd public.house_details%rowtype;
  v_has_hd boolean := false;
  v_updated_details public.house_details%rowtype;
  v_has_updated_details boolean := false;
  v_details_row_version bigint := null;
  v_official_ward text := null;
  v_official_locality text := null;
  v_details_ward text := null;
  v_details_locality text := null;
  v_was_head boolean := false;
  v_will_be_head boolean := false;
  v_today date;
  v_calc_age integer := null;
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
begin
  if p_house_id is null or p_member_id is null then
    raise exception 'Missing house_id or member_id' using errcode = '22023';
  end if;

  if p_updates is null or pg_catalog.jsonb_typeof(p_updates) <> 'object' then
    raise exception 'Member payload must be a JSON object' using errcode = '22023';
  end if;

  if not exists (select 1 from pg_catalog.jsonb_object_keys(p_updates)) then
    raise exception 'Member payload must include at least one field' using errcode = '22023';
  end if;

  for v_key in select k from pg_catalog.jsonb_object_keys(p_updates) as k loop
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

  if v_house_status not in ('draft', 'pending', 'approved') then
    raise exception 'Household members cannot be edited in current household status (%).', v_house_status
      using errcode = 'P0004';
  end if;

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
    and pg_catalog.lower(pg_catalog.btrim(v_existing.relation)) = 'head';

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

  if p_updates ? 'full_name' then
    v_val := p_updates -> 'full_name';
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

  if p_updates ? 'gender' then
    v_val := p_updates -> 'gender';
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

  if p_updates ? 'date_of_birth' then
    v_val := p_updates -> 'date_of_birth';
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

  if p_updates ? 'age' then
    v_val := p_updates -> 'age';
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

  v_today := (pg_catalog.timezone('Asia/Kolkata', pg_catalog.now()))::date;
  if v_dob is not null then
    if v_dob > v_today then
      raise exception 'Date of birth cannot be in the future' using errcode = '22023';
    end if;
    v_calc_age := pg_catalog.date_part('year', pg_catalog.age(v_today, v_dob))::integer;
    if v_calc_age < 0 or v_calc_age > 130 then
      raise exception 'Age must be a whole number from 0 to 130' using errcode = '22023';
    end if;
  elsif v_age is not null and (v_age < 0 or v_age > 130) then
    raise exception 'Age must be a whole number from 0 to 130' using errcode = '22023';
  end if;

  if p_updates ? 'relation' then
    v_val := p_updates -> 'relation';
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
    if v_relation is not null and pg_catalog.lower(pg_catalog.btrim(v_relation)) = 'hea' then
      if pg_catalog.lower(pg_catalog.btrim(coalesce(v_existing.relation, ''))) <> 'hea' then
        raise exception 'Relationship cannot be incomplete value "hea". Enter a full family relationship or Household Head.'
          using errcode = '22023';
      end if;
    end if;
    if v_relation is not null and pg_catalog.lower(v_relation) = 'head' then
      v_relation := 'Head';
    end if;
  end if;

  v_will_be_head :=
    v_relation is not null
    and pg_catalog.lower(pg_catalog.btrim(v_relation)) = 'head';

  if not v_was_head and v_will_be_head then
    select m.id
      into v_other_head_id
      from public.members as m
     where m.house_id = p_house_id
       and m.id <> p_member_id
       and m.relation is not null
       and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head'
     limit 1;

    if found then
      raise exception 'A Household Head record already exists for this household.'
        using errcode = '23505';
    end if;

    select m.id
      into v_other_hea_id
      from public.members as m
     where m.house_id = p_house_id
       and m.id <> p_member_id
       and m.relation is not null
       and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'hea'
     limit 1;

    if found then
      raise exception 'Legacy incomplete Head ("hea") record exists for this household. Designate or resolve that member before setting another Household Head.'
        using errcode = 'P0004';
    end if;
  end if;

  if p_updates ? 'marital_status' then
    v_val := p_updates -> 'marital_status';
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

  if p_updates ? 'education' then
    v_val := p_updates -> 'education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'occupation' then
    v_val := p_updates -> 'occupation';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'occupation must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'madrasa_education' then
    v_val := p_updates -> 'madrasa_education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_madrasa_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_madrasa_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'madrasa_education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'is_bedridden' then
    v_val := p_updates -> 'is_bedridden';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'is_bedridden must be boolean or null' using errcode = '22023';
    end if;
    v_is_bedridden := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_updates ? 'has_cancer' then
    v_val := p_updates -> 'has_cancer';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_cancer must be boolean or null' using errcode = '22023';
    end if;
    v_has_cancer := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_updates ? 'has_kidney_disease' then
    v_val := p_updates -> 'has_kidney_disease';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_kidney_disease must be boolean or null' using errcode = '22023';
    end if;
    v_has_kidney_disease := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_updates ? 'has_serious_illness' then
    v_val := p_updates -> 'has_serious_illness';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_serious_illness must be boolean or null' using errcode = '22023';
    end if;
    v_has_serious_illness := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_updates ? 'has_disability_over_40_percent' then
    v_val := p_updates -> 'has_disability_over_40_percent';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_disability_over_40_percent must be boolean or null' using errcode = '22023';
    end if;
    v_has_disability := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_updates ? 'has_other_health_condition' then
    v_val := p_updates -> 'has_other_health_condition';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_other_health_condition must be boolean or null' using errcode = '22023';
    end if;
    v_has_other_health := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_updates ? 'other_health_condition_details' then
    v_val := p_updates -> 'other_health_condition_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_other_health_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_other_health_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'other_health_condition_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if v_has_other_health is true then
    if p_require_other_health_details and v_other_health_details is null then
      raise exception 'Please describe the other health condition when marked Yes'
        using errcode = '22023';
    end if;
  else
    v_other_health_details := null;
  end if;

  if p_updates ? 'is_orphan_under_18' then
    v_val := p_updates -> 'is_orphan_under_18';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'is_orphan_under_18 must be boolean or null' using errcode = '22023';
    end if;
    v_is_orphan := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_updates ? 'blood_group' then
    v_val := p_updates -> 'blood_group';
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

  if p_updates ? 'interested_in_blood_donation' then
    v_val := p_updates -> 'interested_in_blood_donation';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'interested_in_blood_donation must be boolean or null' using errcode = '22023';
    end if;
    v_interested_blood := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_updates ? 'remarks' then
    v_val := p_updates -> 'remarks';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_remarks := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_remarks := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'remarks must be a string or null' using errcode = '22023';
    end if;
  end if;

  select hd.*
    into v_hd
    from public.house_details as hd
   where hd.house_id = p_house_id
   order by hd.id
   limit 1;
  v_has_hd := found;

  if v_will_be_head and pg_catalog.length(pg_catalog.btrim(coalesce(v_full_name, ''))) = 0 then
    if v_has_hd and pg_catalog.length(pg_catalog.btrim(coalesce(v_hd.head_name, ''))) > 0 then
      raise exception 'Household Head full name is required while House Details has a head name.'
        using errcode = '22023';
    end if;
  end if;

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

  v_official_ward := nullif(pg_catalog.btrim(coalesce(p_locks ->> 'mahall_ward_number', '')), '');
  v_official_locality := nullif(pg_catalog.btrim(coalesce(p_locks ->> 'locality', '')), '');

  if v_will_be_head then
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
          p_locks ->> 'mahall_house_number',
          v_official_ward,
          v_official_locality,
          v_saved.full_name
        )
        returning * into v_updated_details;
        v_has_updated_details := true;
        v_details_row_version := v_updated_details.row_version;
      end if;
    elsif pg_catalog.btrim(coalesce(v_hd.head_name, '')) is distinct from
          pg_catalog.btrim(coalesce(v_saved.full_name, '')) then
      v_details_ward := nullif(pg_catalog.btrim(coalesce(v_hd.mahall_ward_number, '')), '');
      v_details_locality := nullif(pg_catalog.btrim(coalesce(v_hd.locality, '')), '');
      if (v_details_ward is not null and v_official_ward is distinct from v_details_ward) or
         (v_details_locality is not null and v_official_locality is distinct from v_details_locality) then
        update public.houses as h
           set mahall_ward_number = coalesce(v_details_ward, h.mahall_ward_number),
               locality = coalesce(v_details_locality, h.locality)
         where h.id = p_house_id
           and (
             h.mahall_ward_number is distinct from coalesce(v_details_ward, h.mahall_ward_number) or
             h.locality is distinct from coalesce(v_details_locality, h.locality)
           );
      end if;
      update public.house_details
         set head_name = v_saved.full_name
       where id = v_hd.id
         and house_id = p_house_id
      returning * into v_updated_details;
      v_has_updated_details := true;
      v_details_row_version := v_updated_details.row_version;
    end if;
  elsif v_was_head and not v_will_be_head then
    if v_has_hd and v_hd.head_name is not null then
      v_details_ward := nullif(pg_catalog.btrim(coalesce(v_hd.mahall_ward_number, '')), '');
      v_details_locality := nullif(pg_catalog.btrim(coalesce(v_hd.locality, '')), '');
      if (v_details_ward is not null and v_official_ward is distinct from v_details_ward) or
         (v_details_locality is not null and v_official_locality is distinct from v_details_locality) then
        update public.houses as h
           set mahall_ward_number = coalesce(v_details_ward, h.mahall_ward_number),
               locality = coalesce(v_details_locality, h.locality)
         where h.id = p_house_id
           and (
             h.mahall_ward_number is distinct from coalesce(v_details_ward, h.mahall_ward_number) or
             h.locality is distinct from coalesce(v_details_locality, h.locality)
           );
      end if;
      update public.house_details
         set head_name = null
       where id = v_hd.id
         and house_id = p_house_id
      returning * into v_updated_details;
      v_has_updated_details := true;
      v_details_row_version := v_updated_details.row_version;
    end if;
  end if;

  if not v_has_updated_details and v_has_hd then
    v_updated_details := v_hd;
    v_has_updated_details := true;
  end if;

  return pg_catalog.jsonb_build_object(
    'member', pg_catalog.jsonb_build_object(
      'id', v_saved.id,
      'house_id', v_saved.house_id,
      'full_name', v_saved.full_name,
      'gender', v_saved.gender,
      'date_of_birth', v_saved.date_of_birth,
      'age', v_saved.age,
      'relation', v_saved.relation,
      'marital_status', v_saved.marital_status,
      'education', v_saved.education,
      'occupation', v_saved.occupation,
      'madrasa_education', v_saved.madrasa_education,
      'disease', v_saved.disease,
      'is_bedridden', v_saved.is_bedridden,
      'has_cancer', v_saved.has_cancer,
      'has_kidney_disease', v_saved.has_kidney_disease,
      'has_serious_illness', v_saved.has_serious_illness,
      'has_disability_over_40_percent', v_saved.has_disability_over_40_percent,
      'has_other_health_condition', v_saved.has_other_health_condition,
      'other_health_condition_details', v_saved.other_health_condition_details,
      'is_orphan_under_18', v_saved.is_orphan_under_18,
      'blood_group', v_saved.blood_group,
      'interested_in_blood_donation', v_saved.interested_in_blood_donation,
      'remarks', v_saved.remarks,
      'row_version', v_saved.row_version,
      'updated_at', v_saved.updated_at
    ),
    'details', case
      when v_has_updated_details then pg_catalog.jsonb_build_object(
        'id', v_updated_details.id,
        'house_id', v_updated_details.house_id,
        'mahall_house_number', v_updated_details.mahall_house_number,
        'head_name', v_updated_details.head_name,
        'father_name', v_updated_details.father_name,
        'father_alive', v_updated_details.father_alive,
        'house_name', v_updated_details.house_name,
        'mahall_ward_number', v_updated_details.mahall_ward_number,
        'locality', v_updated_details.locality,
        'phone_number', v_updated_details.phone_number,
        'whatsapp_number', v_updated_details.whatsapp_number,
        'house_type', v_updated_details.house_type,
        'ration_card_type', v_updated_details.ration_card_type,
        'expected_member_count', v_updated_details.expected_member_count,
        'row_version', v_updated_details.row_version,
        'updated_at', v_updated_details.updated_at
      )
      else null
    end,
    'details_row_version', v_details_row_version
  );
end;
$$;

revoke all on function public.apply_member_update_internal(
  uuid, uuid, bigint, jsonb, jsonb, boolean
) from public, anon, authenticated, service_role;

-- ============================================================================
-- 4. Ownership Alignment & Post-Migration Assertions
-- ============================================================================
do $ownership_and_postconditions$
declare
  v_owner_oid oid;
  v_owner_name text;
  v_fn_name text;
  v_proc record;
begin
  v_owner_oid := pg_catalog.current_setting('mahall_ward_unlock.pre_owner_oid')::oid;
  v_owner_name := pg_catalog.pg_get_userbyid(v_owner_oid);

  if v_owner_name is null then
    raise exception 'Could not determine established RPC owner name';
  end if;

  execute pg_catalog.format(
    'alter function public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.apply_member_update_internal(uuid, uuid, bigint, jsonb, jsonb, boolean) owner to %I',
    v_owner_name
  );

  if (select count(*) from public.houses) <> pg_catalog.current_setting('mahall_ward_unlock.pre_houses_count')::bigint or
     (select count(*) from public.house_details) <> pg_catalog.current_setting('mahall_ward_unlock.pre_details_count')::bigint or
     (select count(*) from public.members) <> pg_catalog.current_setting('mahall_ward_unlock.pre_members_count')::bigint then
    raise exception 'Postcondition failed: existing household or member row counts changed unexpectedly';
  end if;

  foreach v_fn_name in array array[
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)',
    'public.apply_member_update_internal(uuid, uuid, bigint, jsonb, jsonb, boolean)'
  ] loop
    select p.prosecdef, p.proconfig, p.proowner, p.prorettype
      into v_proc
      from pg_catalog.pg_proc as p
     where p.oid = pg_catalog.to_regprocedure(v_fn_name);

    if not found or
       v_proc.prosecdef is distinct from true or
       v_proc.proconfig is null or
       not (v_proc.proconfig @> array['search_path=""']::text[]) or
       v_proc.proowner is distinct from v_owner_oid or
       v_proc.prorettype <> 'pg_catalog.jsonb'::regtype or
       has_function_privilege('public', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('service_role', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: private helper % security configuration invalid', v_fn_name;
    end if;
  end loop;

  if exists (
    select 1
      from pg_catalog.pg_proc as p
     where p.oid = pg_catalog.to_regprocedure(
       'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)'
     )
       and (
         pg_catalog.strpos(p.prosrc, 'Official house ward (%) cannot be changed') > 0 or
         pg_catalog.strpos(p.prosrc, 'Official house locality (%) cannot be changed') > 0 or
         pg_catalog.strpos(p.prosrc, 'Stored household ward or locality conflicts with the official house assignment') > 0
       )
  ) then
    raise exception 'Postcondition failed: apply_house_details_mutation still blocks ward or locality edits';
  end if;

  if exists (
    select 1
      from pg_catalog.pg_proc as p
     where p.oid = pg_catalog.to_regprocedure(
       'public.apply_member_update_internal(uuid, uuid, bigint, jsonb, jsonb, boolean)'
     )
       and (
         pg_catalog.strpos(p.prosrc, 'Stored household ward conflicts with the official house assignment') > 0 or
         pg_catalog.strpos(p.prosrc, 'Stored household locality conflicts with the official house assignment') > 0
       )
  ) then
    raise exception 'Postcondition failed: apply_member_update_internal still blocks head_name sync on stale ward/locality';
  end if;

  if not has_function_privilege('authenticated', 'public.autosave_house_details(uuid, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('anon', 'public.autosave_house_details(uuid, bigint, jsonb)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.staff_save_house_details(uuid, uuid, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.staff_save_house_details(uuid, uuid, bigint, jsonb)', 'EXECUTE') then
    raise exception 'Postcondition failed: wrapper RPC grants invalid';
  end if;
end;
$ownership_and_postconditions$;

commit;
