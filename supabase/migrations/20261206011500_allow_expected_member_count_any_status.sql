-- ============================================================================
-- Migration: 20261206011500_allow_expected_member_count_any_status.sql
-- Description: Allows expected_member_count to be updated at any time across
--              Draft, Pending Review, and Approved households by both household
--              owners (via autosave_house_details) and active Admin/Committee
--              staff (via staff_save_house_details).
--
-- Guarantees preserved:
-- 1. Expected member count must remain a positive integer (1..2147483647).
--    Clearing expected_member_count to NULL remains restricted to Draft status.
-- 2. All other status-restricted House Details integrity rules remain enforced
--    (non-Draft head_name/house_name/phone_number required; official ward and
--    locality locks unchanged; protected/unknown update keys rejected).
-- 3. Updating expected_member_count never modifies public.members and never
--    downgrades or alters Pending Review / Approved status or is_approved.
--    Draft auto-completion continues to advance Draft -> Pending Review only
--    when all completeness criteria (including Head & member count match) pass.
-- 4. Preserves all advisory/row locks, FOR SHARE staff checks, row_version
--    optimistic concurrency, SECURITY DEFINER, empty search_path, ownership,
--    and execute grants.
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
  v_houses_owner oid;
  v_details_owner oid;
  v_members_owner oid;
  v_fn_name text;
  v_fn_snapshot record;
  v_baseline_owner oid;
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

  if not exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.house_details'::regclass
       and a.attname = 'expected_member_count'
       and a.attnum > 0
       and not a.attisdropped
  ) then
    raise exception 'Preflight failed: prerequisite expected_member_count column missing on house_details';
  end if;

  foreach v_fn_name in array array[
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)',
    'public.autosave_house_details(uuid, bigint, jsonb)',
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.evaluate_and_apply_household_completion(uuid)',
    'public.compute_household_completeness(uuid)'
  ] loop
    select p.prosecdef, p.proconfig, p.proowner
      into v_fn_snapshot
      from pg_catalog.pg_proc as p
     where p.oid = v_fn_name::regprocedure;

    if not found or
       v_fn_snapshot.prosecdef is distinct from true or
       v_fn_snapshot.proconfig is null or
       not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) or
       v_fn_snapshot.proowner <> v_baseline_owner or
       not pg_catalog.pg_has_role(v_fn_snapshot.proowner, 'MEMBER') then
      raise exception 'Preflight failed: function % missing or has unexpected owner/security settings', v_fn_name;
    end if;
  end loop;

  select count(*) into v_houses_count from public.houses;
  select count(*) into v_details_count from public.house_details;
  select count(*) into v_members_count from public.members;
  select count(*) filter (where expected_member_count is not null)
    into v_non_null_expected_count
    from public.house_details;

  perform pg_catalog.set_config('mahall_expected_unlock.pre_houses_count', v_houses_count::text, true);
  perform pg_catalog.set_config('mahall_expected_unlock.pre_details_count', v_details_count::text, true);
  perform pg_catalog.set_config('mahall_expected_unlock.pre_members_count', v_members_count::text, true);
  perform pg_catalog.set_config('mahall_expected_unlock.pre_non_null_expected', v_non_null_expected_count::text, true);
  perform pg_catalog.set_config('mahall_expected_unlock.pre_owner', v_baseline_owner::text, true);
end $$;

-- ============================================================================
-- 2. Update Shared House Details Mutation Helper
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
  v_existing record;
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
  v_head_member record;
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
    into v_head_member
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
      v_head_name := nullif(pg_catalog.btrim(coalesce(v_head_member.full_name, '')), '');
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
     pg_catalog.btrim(coalesce(v_head_member.full_name, '')) is distinct from v_saved.head_name then
    update public.members
       set full_name = v_saved.head_name
     where id = v_head_member.id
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
-- 3. Postcondition Verification
-- ============================================================================
do $$
declare
  v_fn_name text;
  v_fn_snapshot record;
  v_apply_src text;
begin
  if (select count(*) from public.houses) <> pg_catalog.current_setting('mahall_expected_unlock.pre_houses_count')::bigint or
     (select count(*) from public.house_details) <> pg_catalog.current_setting('mahall_expected_unlock.pre_details_count')::bigint or
     (select count(*) from public.members) <> pg_catalog.current_setting('mahall_expected_unlock.pre_members_count')::bigint or
     (select count(*) filter (where expected_member_count is not null) from public.house_details) <>
       pg_catalog.current_setting('mahall_expected_unlock.pre_non_null_expected')::bigint then
    raise exception 'Postcondition failed: existing household data or expected_member_count changed unexpectedly';
  end if;

  if not has_function_privilege('authenticated', 'public.autosave_house_details(uuid, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('anon', 'public.autosave_house_details(uuid, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('public', 'public.autosave_house_details(uuid, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('service_role', 'public.autosave_house_details(uuid, bigint, jsonb)', 'EXECUTE') then
    raise exception 'Postcondition failed: incorrect EXECUTE privilege on public.autosave_house_details';
  end if;

  if not has_function_privilege('service_role', 'public.staff_save_house_details(uuid, uuid, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.staff_save_house_details(uuid, uuid, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('anon', 'public.staff_save_house_details(uuid, uuid, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('public', 'public.staff_save_house_details(uuid, uuid, bigint, jsonb)', 'EXECUTE') then
    raise exception 'Postcondition failed: incorrect EXECUTE privilege on public.staff_save_house_details';
  end if;

  foreach v_fn_name in array array[
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)',
    'public.evaluate_and_apply_household_completion(uuid)',
    'public.compute_household_completeness(uuid)'
  ] loop
    if has_function_privilege('public', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('service_role', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: internal helper % must not be externally executable', v_fn_name;
    end if;
  end loop;

  foreach v_fn_name in array array[
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)',
    'public.autosave_house_details(uuid, bigint, jsonb)',
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.evaluate_and_apply_household_completion(uuid)',
    'public.compute_household_completeness(uuid)'
  ] loop
    select p.prosecdef, p.proconfig, p.proowner, p.prosrc
      into v_fn_snapshot
      from pg_catalog.pg_proc as p
     where p.oid = v_fn_name::regprocedure;

    if not found or
       v_fn_snapshot.prosecdef is distinct from true or
       v_fn_snapshot.proconfig is null or
       not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) or
       v_fn_snapshot.proowner::text <> pg_catalog.current_setting('mahall_expected_unlock.pre_owner') or
       not pg_catalog.pg_has_role(v_fn_snapshot.proowner, 'MEMBER') then
      raise exception 'Postcondition failed: function % ownership, SECURITY DEFINER, or search_path drifted', v_fn_name;
    end if;

    if v_fn_name like 'public.apply_house_details_mutation(%' then
      v_apply_src := v_fn_snapshot.prosrc;
      if v_apply_src ~* 'Expected member count cannot be set or changed directly after submission or approval' or
         v_apply_src ~* 'expected member count must match' then
        raise exception 'Postcondition failed: apply_house_details_mutation still contains status or actual-count lock';
      end if;
      if v_apply_src !~* 'Expected member count cannot be cleared once submitted or approved' then
        raise exception 'Postcondition failed: apply_house_details_mutation must forbid clearing expected_member_count after submission or approval';
      end if;
    end if;
  end loop;
end $$;

commit;
