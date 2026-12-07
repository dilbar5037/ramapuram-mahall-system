-- ============================================================================
-- Migration: 20261205210000_unified_head_member_and_count.sql
-- Description: Enforces the unified household member model where every
--              household resident—including the Household Head—has one
--              complete personal record in public.members.
--
-- Rules & Guarantees:
-- 1. Canonical Head designation: public.members.relation = 'Head' (normalized
--    case- and whitespace-insensitively on uniqueness checks). No Boolean Head
--    column, no duplicate member table, and no duplicate count column.
-- 2. Partial unique index idx_members_one_head_per_house enforces at most one
--    Head per household (ignoring NULL / empty / non-Head relations).
-- 3. Canonical population formula:
--      household_population = COUNT(public.members WHERE house_id = p_house_id)
--    Never adds +1 for house_details.head_name.
-- 4. Atomic head-name synchronization under acquire_household_mutation_locks:
--    - autosave_member syncs public.house_details.head_name when inserting or
--      updating the designated Head row.
--    - apply_house_details_mutation (used by autosave_house_details and
--      staff_save_house_details) syncs the designated Head row's full_name
--      when house_details.head_name changes.
--    - Blocks unsafe Head deletion or demotion and blocks converting existing
--      non-Head relations (e.g. Daughter/Son) into Head.
-- 5. Completion evaluator requires exactly 1 valid Head member matching
--    house_details.head_name, plus valid expected_member_count = COUNT(members),
--    valid all-member full_name/gender, and valid core house details.
-- 6. Supports one-person households (1 Head row, expected_member_count = 1).
-- 7. Adds strictly scoped staff_add_legacy_approved_head_member(...) for adding
--    the missing Head record on legacy Approved households without touching
--    approval state, approval history, Daughter/Son rows, or NULL expected count.
-- 8. Extends staff_reconcile_legacy_expected_member_count(...) to allow
--    eligible legacy Approved (and Pending) households once Head exists,
--    preserving explicit count confirmation, integer bounds (1..2147483647),
--    row_version checks, and existing approval state.
-- 9. Preserves all existing data cleanly (zero backfills or overwrites).
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- Acquire locks in consistent parent-to-child order before DDL/function updates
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
  v_duplicate_heads bigint;
  v_houses_owner oid;
  v_details_owner oid;
  v_members_owner oid;
  v_fn_owner oid;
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

  select p.proowner
    into v_fn_owner
    from pg_catalog.pg_proc as p
   where p.oid = 'public.compute_household_completeness(uuid)'::regprocedure;

  if v_fn_owner is null or
     v_fn_owner <> v_houses_owner or
     not pg_catalog.pg_has_role(v_fn_owner, 'MEMBER') then
    raise exception 'Preflight failed: compute_household_completeness owner must match core table owner and be a member of current role';
  end if;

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

  if exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.members'::regclass
       and a.attname in ('is_head', 'is_household_head')
       and a.attnum > 0
       and not a.attisdropped
  ) then
    raise exception 'Preflight failed: unexpected boolean head column already exists on public.members';
  end if;

  select count(*)
    into v_duplicate_heads
    from (
      select m.house_id
        from public.members as m
       where m.relation is not null
         and lower(pg_catalog.btrim(m.relation)) = 'head'
       group by m.house_id
      having count(*) > 1
    ) as dup_heads;

  if v_duplicate_heads > 0 then
    raise exception 'Preflight failed: % household(s) already contain multiple Head records in public.members',
      v_duplicate_heads;
  end if;

  select count(*) into v_houses_count from public.houses;
  select count(*) into v_details_count from public.house_details;
  select count(*) into v_members_count from public.members;
  select count(*) filter (where expected_member_count is not null)
    into v_non_null_expected_count
    from public.house_details;

  perform pg_catalog.set_config('mahall_unified.pre_houses_count', v_houses_count::text, true);
  perform pg_catalog.set_config('mahall_unified.pre_details_count', v_details_count::text, true);
  perform pg_catalog.set_config('mahall_unified.pre_members_count', v_members_count::text, true);
  perform pg_catalog.set_config('mahall_unified.pre_non_null_expected', v_non_null_expected_count::text, true);
  perform pg_catalog.set_config('mahall_unified.pre_houses_owner', v_houses_owner::text, true);
  perform pg_catalog.set_config('mahall_unified.pre_fn_owner', v_fn_owner::text, true);
end $$;

-- ============================================================================
-- 2. Enforce At Most One Normalized 'Head' Member Per Household
-- ============================================================================
create unique index if not exists idx_members_one_head_per_house
  on public.members (house_id)
  where relation is not null
    and lower(pg_catalog.btrim(relation)) = 'head';

-- ============================================================================
-- 3. Update Internal Evaluator & Shared house_details Mutation Helper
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
  v_house record;
  v_details record;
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
  v_head_member record;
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
      into v_head_member
      from public.members as m
     where m.house_id = p_house_id
       and m.relation is not null
       and lower(pg_catalog.btrim(m.relation)) = 'head'
     limit 1;

    v_head_member_valid :=
      pg_catalog.length(pg_catalog.btrim(coalesce(v_head_member.full_name, ''))) > 0
      and v_head_member.gender in ('Male', 'Female', 'Other');

    v_head_name_matches :=
      v_has_head_name
      and v_head_member_valid
      and v_head_name = pg_catalog.btrim(coalesce(v_head_member.full_name, ''));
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
    'head_member_id', case when v_has_head_member then v_head_member.id else null end,
    'head_member_name', case when v_has_head_member then v_head_member.full_name else null end,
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
  v_actual_members integer := 0;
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
    if not v_is_draft then
      raise exception 'Expected member count cannot be set or changed directly after submission or approval.'
        using errcode = 'P0004';
    end if;
    v_val := p_updates -> 'expected_member_count';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_expected_member_count := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'number'
      and (v_val #>> '{}') ~ '^[0-9]+$' then
      if pg_catalog.length(v_val #>> '{}') > 10 then
        raise exception 'Expected member count must be a whole number from 1 to 2147483647 or null'
          using errcode = '22023';
      end if;
      v_expected_bigint := (v_val #>> '{}')::bigint;
      if v_expected_bigint < 1 or v_expected_bigint > 2147483647 then
        raise exception 'Expected member count must be a whole number from 1 to 2147483647 or null'
          using errcode = '22023';
      end if;
      v_expected_member_count := v_expected_bigint::integer;
    else
      raise exception 'Expected member count must be a whole number from 1 to 2147483647 or null'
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
        raise exception 'Submitted or approved household currently has % registered member(s) (including the Household Head); expected member count must match (%).',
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
-- 4. Update Owner Member Autosave & Safe Deletion RPCs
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
  v_hd record;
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

  select hd.id, hd.head_name, hd.row_version
    into v_hd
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
    if v_has_hd and pg_catalog.length(pg_catalog.btrim(coalesce(v_hd.head_name, ''))) > 0 then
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
    elsif pg_catalog.btrim(coalesce(v_hd.head_name, '')) is distinct from
          pg_catalog.btrim(coalesce(v_saved.full_name, '')) then
      update public.house_details
         set head_name = v_saved.full_name
       where id = v_hd.id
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

  select m.id, m.row_version, m.relation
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

  if v_member.relation is not null and lower(pg_catalog.btrim(v_member.relation)) = 'head' then
    raise exception 'The Household Head record cannot be deleted directly.'
      using errcode = 'P0004';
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

-- ============================================================================
-- 5. Update Submission & Approval Evaluators With Canonical Head Checks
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
    elsif not coalesce((v_comp ->> 'has_head_member')::boolean, false) then
      raise exception 'Household Head member record (Relation = Head) is required before submission';
    elsif not coalesce((v_comp ->> 'head_member_valid')::boolean, false) then
      raise exception 'Household Head member record must have a valid full name and gender (Male, Female, or Other)';
    elsif not coalesce((v_comp ->> 'head_name_matches')::boolean, false) then
      raise exception 'Household Head Name in House Details must match the Household Head member full name';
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

  -- Lock the acting staff member's committee_members row FOR SHARE before
  -- acquiring any household mutation locks.
  -- Locks acquired by this function: committee_members (actor FOR SHARE) ->
  --   acquire_household_mutation_locks(p_house_id) (771903 -> 2102 -> houses ->
  --   house_details -> members). Does NOT acquire advisory lock (771902, 1)
  --   or lock public.approvals. Compatible without cycles with concurrent
  --   removal/deactivation RPCs (which acquire (771902, 1) -> committee_members
  --   -> [771903 target user] -> [approvals FOR UPDATE]).
  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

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

  -- Lock the acting staff member's committee_members row FOR SHARE before
  -- acquiring any household mutation locks.
  -- Locks acquired by this function: committee_members (actor FOR SHARE) ->
  --   acquire_household_mutation_locks(p_house_id) (771903 -> 2102 -> houses ->
  --   house_details -> members). This function does NOT acquire (771902, 1).
  -- Concurrent committee removal/deactivation operations (remove_committee_member_safely,
  --   deactivate_committee_member_safely, set_committee_member_role_safely) acquire
  --   (771902, 1) -> committee_members (caller FOR SHARE -> target FOR UPDATE)
  --   -> [771903 target user] -> [approvals FOR UPDATE], and never lock 2102 or houses.
  -- Since committee_members precedes 771903 in all paths, staff submission serializes
  -- cleanly with concurrent deactivation or removal without lock-order cycles.
  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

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
    elsif not coalesce((v_comp ->> 'has_head_member')::boolean, false) then
      raise exception 'Add the Household Head member record (Relation = Head) before submitting'
        using errcode = '22023';
    elsif not coalesce((v_comp ->> 'head_member_valid')::boolean, false) then
      raise exception 'Complete full name and gender on the Household Head member record before submitting'
        using errcode = '22023';
    elsif not coalesce((v_comp ->> 'head_name_matches')::boolean, false) then
      raise exception 'Household Head Name in House Details must match the Household Head member full name'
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
      raise exception 'All family members must have a nonblank full name and valid gender (Male, Female, or Other)'
        using errcode = '22023';
    end if;
  end if;

  select h.id, h.mahall_house_number, h.status, h.is_approved,
         h.mahall_ward_number, h.locality
    into v_house_row
    from public.houses as h
   where h.id = p_house_id;

  return pg_catalog.jsonb_build_object(
    'household', pg_catalog.jsonb_build_object(
      'id', v_house_row.id,
      'mahall_house_number', v_house_row.mahall_house_number,
      'status', v_house_row.status,
      'is_approved', coalesce(v_house_row.is_approved, false),
      'mahall_ward_number', v_house_row.mahall_ward_number,
      'locality', v_house_row.locality
    ),
    'completeness', v_comp
  );
end;
$$;

revoke all on function public.staff_submit_household(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.staff_submit_household(uuid, uuid)
  to service_role;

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

  -- Lock the acting staff member's committee_members row FOR SHARE before
  -- acquiring any household mutation locks.
  -- Locks acquired by this function: committee_members (actor FOR SHARE) ->
  --   acquire_household_mutation_locks(p_house_id) (771903 -> 2102 -> houses ->
  --   house_details -> members). It does NOT acquire (771902, 1) or touch approvals.
  -- Concurrent committee removal/deactivation operations acquire (771902, 1) ->
  --   committee_members (caller FOR SHARE -> target FOR UPDATE) -> [771903 target user]
  --   -> [approvals FOR UPDATE], never locking 2102 or houses. Because committee_members
  --   always precedes 771903, approval serializes with deactivation without deadlocks.
  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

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
    elsif not coalesce((v_comp ->> 'has_head_member')::boolean, false) then
      v_err_msg := 'Household cannot be approved: Household Head member record (Relation = Head) is missing.';
    elsif not coalesce((v_comp ->> 'head_member_valid')::boolean, false) then
      v_err_msg := 'Household cannot be approved: Household Head member must have valid full name and gender.';
    elsif not coalesce((v_comp ->> 'head_name_matches')::boolean, false) then
      v_err_msg := 'Household cannot be approved: Household Head Name in House Details must match the Household Head member full name.';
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

-- ============================================================================
-- 6. Staff Legacy Corrections: Approved Missing-Head, Approved Family Member &
--    Exact Expected-Count Reconciliation
-- ============================================================================
-- Internal shared helper for adding a verified Head (p_require_head = true) or
-- verified additional family member (p_require_head = false) on an Approved
-- legacy household whose expected_member_count is still NULL.
-- Preserves Approved status, approval history, existing members, and NULL count.
create or replace function public.insert_legacy_approved_member_internal(
  p_staff_user_id uuid,
  p_house_id uuid,
  p_expected_details_row_version bigint,
  p_member_payload jsonb,
  p_require_head boolean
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
  v_existing_details public.house_details%rowtype;
  v_updated_details public.house_details%rowtype;
  v_key text;
  v_val jsonb;
  v_str text;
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
  v_comp jsonb;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null then
    raise exception 'Valid household ID is required' using errcode = '22023';
  end if;

  if p_expected_details_row_version is null or p_expected_details_row_version < 1 then
    raise exception 'Valid integer expected_details_row_version is required'
      using errcode = '22023';
  end if;

  if p_member_payload is null or pg_catalog.jsonb_typeof(p_member_payload) <> 'object' then
    raise exception 'Member payload must be a JSON object' using errcode = '22023';
  end if;

  for v_key in select k from pg_catalog.jsonb_object_keys(p_member_payload) as k loop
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

  -- Locks acquired by this helper:
  --   1. public.committee_members (acting staff row FOR SHARE)
  --   2. acquire_household_mutation_locks(p_house_id):
  --      advisory lock 771903 (linked household user) -> 2102 (house number)
  --      -> houses FOR UPDATE -> house_details FOR UPDATE -> members FOR UPDATE.
  -- This helper does NOT acquire advisory lock (771902, 1) and does not lock
  -- public.approvals. Concurrent removal/deactivation RPCs (which acquire
  -- (771902, 1) -> committee_members caller FOR SHARE -> target FOR UPDATE ->
  -- [771903 target user] -> [approvals FOR UPDATE]) never lock 2102/houses, and
  -- both paths acquire committee_members BEFORE 771903, preventing deadlocks.
  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

  if not found or coalesce(v_staff.is_active, false) is false or
     v_staff.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_house_status := coalesce(v_locks ->> 'status', '');
  v_is_approved := coalesce((v_locks ->> 'is_approved')::boolean, false);

  if v_house_status <> 'approved' or not v_is_approved then
    raise exception 'Legacy member addition via staff is strictly restricted to approved households.'
      using errcode = 'P0004';
  end if;

  select hd.*
    into v_existing_details
    from public.house_details as hd
   where hd.house_id = p_house_id
   limit 1;

  if not found then
    raise exception 'Household details record does not exist yet for this household'
      using errcode = 'P0002';
  end if;

  if v_existing_details.row_version <> p_expected_details_row_version then
    raise exception 'This household record was modified by someone else. Reload the latest details before adding the member.'
      using errcode = '40001';
  end if;

  if v_existing_details.expected_member_count is not null then
    raise exception 'Legacy approved member addition is only allowed while expected_member_count is unset (NULL).'
      using errcode = 'P0004';
  end if;

  if p_require_head then
    if exists (
      select 1
        from public.members as m
       where m.house_id = p_house_id
         and m.relation is not null
         and lower(pg_catalog.btrim(m.relation)) = 'head'
    ) then
      raise exception 'This household already has a designated Household Head member record.'
        using errcode = '23505';
    end if;

    if p_member_payload ? 'relation' then
      v_val := p_member_payload -> 'relation';
      if pg_catalog.jsonb_typeof(v_val) <> 'string' then
        raise exception 'Relation must be Head' using errcode = '22023';
      end if;
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is null or lower(v_str) <> 'head' then
        raise exception 'Legacy Head member creation strictly permits relation = Head.'
          using errcode = '22023';
      end if;
    end if;
    v_relation := 'Head';
  else
    if not (p_member_payload ? 'relation') then
      raise exception 'Relation to Head is required for additional family members'
        using errcode = '22023';
    end if;
    v_val := p_member_payload -> 'relation';
    if pg_catalog.jsonb_typeof(v_val) <> 'string' then
      raise exception 'Relation to Head must be a non-empty string' using errcode = '22023';
    end if;
    v_relation := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    if v_relation is null then
      raise exception 'Relation to Head is required for additional family members'
        using errcode = '22023';
    end if;
    if pg_catalog.length(v_relation) > 80 then
      raise exception 'Relation to Head must not exceed 80 characters'
        using errcode = '22023';
    end if;
    if lower(v_relation) = 'head' then
      raise exception 'Relation cannot be Head here. Use the dedicated Household Head operation instead.'
        using errcode = '22023';
    end if;
  end if;

  if not (p_member_payload ? 'full_name') then
    raise exception 'Member full name is required' using errcode = '22023';
  end if;
  v_val := p_member_payload -> 'full_name';
  if pg_catalog.jsonb_typeof(v_val) <> 'string' then
    raise exception 'Member full name is required' using errcode = '22023';
  end if;
  v_full_name := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
  if v_full_name is null then
    raise exception 'Member full name is required' using errcode = '22023';
  end if;
  if pg_catalog.length(v_full_name) > 150 then
    raise exception 'Full name must not exceed 150 characters' using errcode = '22023';
  end if;

  if not (p_member_payload ? 'gender') then
    raise exception 'Member gender (Male, Female, or Other) is required'
      using errcode = '22023';
  end if;
  v_val := p_member_payload -> 'gender';
  if pg_catalog.jsonb_typeof(v_val) <> 'string' then
    raise exception 'Member gender (Male, Female, or Other) is required'
      using errcode = '22023';
  end if;
  v_gender := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
  if v_gender is null or v_gender not in ('Male', 'Female', 'Other') then
    raise exception 'Gender must be Male, Female, or Other' using errcode = '22023';
  end if;

  if p_member_payload ? 'date_of_birth' then
    v_val := p_member_payload -> 'date_of_birth';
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

  if p_member_payload ? 'age' then
    v_val := p_member_payload -> 'age';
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

  if p_member_payload ? 'marital_status' then
    v_val := p_member_payload -> 'marital_status';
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

  if p_member_payload ? 'education' then
    v_val := p_member_payload -> 'education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_member_payload ? 'occupation' then
    v_val := p_member_payload -> 'occupation';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'occupation must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_member_payload ? 'madrasa_education' then
    v_val := p_member_payload -> 'madrasa_education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_madrasa_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_madrasa_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'madrasa_education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_member_payload ? 'is_bedridden' then
    v_val := p_member_payload -> 'is_bedridden';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'is_bedridden must be boolean or null' using errcode = '22023';
    end if;
    v_is_bedridden := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_member_payload ? 'has_cancer' then
    v_val := p_member_payload -> 'has_cancer';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_cancer must be boolean or null' using errcode = '22023';
    end if;
    v_has_cancer := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_member_payload ? 'has_kidney_disease' then
    v_val := p_member_payload -> 'has_kidney_disease';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_kidney_disease must be boolean or null' using errcode = '22023';
    end if;
    v_has_kidney_disease := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_member_payload ? 'has_serious_illness' then
    v_val := p_member_payload -> 'has_serious_illness';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_serious_illness must be boolean or null' using errcode = '22023';
    end if;
    v_has_serious_illness := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_member_payload ? 'has_disability_over_40_percent' then
    v_val := p_member_payload -> 'has_disability_over_40_percent';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_disability_over_40_percent must be boolean or null' using errcode = '22023';
    end if;
    v_has_disability := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_member_payload ? 'has_other_health_condition' then
    v_val := p_member_payload -> 'has_other_health_condition';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'has_other_health_condition must be boolean or null' using errcode = '22023';
    end if;
    v_has_other_health := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_member_payload ? 'other_health_condition_details' then
    v_val := p_member_payload -> 'other_health_condition_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_other_health_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_other_health_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'other_health_condition_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if v_has_other_health is true then
    if v_other_health_details is null then
      raise exception 'Please describe the other health condition when marked Yes'
        using errcode = '22023';
    end if;
  else
    v_other_health_details := null;
  end if;

  if p_member_payload ? 'is_orphan_under_18' then
    v_val := p_member_payload -> 'is_orphan_under_18';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'is_orphan_under_18 must be boolean or null' using errcode = '22023';
    end if;
    v_is_orphan := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_member_payload ? 'blood_group' then
    v_val := p_member_payload -> 'blood_group';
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

  if p_member_payload ? 'interested_in_blood_donation' then
    v_val := p_member_payload -> 'interested_in_blood_donation';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'interested_in_blood_donation must be boolean or null' using errcode = '22023';
    end if;
    v_interested_blood := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
  end if;

  if p_member_payload ? 'remarks' then
    v_val := p_member_payload -> 'remarks';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_remarks := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_remarks := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
    else
      raise exception 'remarks must be a string or null' using errcode = '22023';
    end if;
  end if;

  insert into public.members (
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

  -- Synchronize house_details.head_name when adding Head and advance
  -- house_details.row_version atomically so concurrent legacy additions or
  -- count reconciliation carrying a stale row_version fail with 40001.
  update public.house_details
     set head_name = case
                       when p_require_head then v_saved.full_name
                       else v_existing_details.head_name
                     end,
         updated_at = pg_catalog.now()
   where id = v_existing_details.id
     and house_id = p_house_id
     and expected_member_count is null
     and row_version = p_expected_details_row_version
  returning * into v_updated_details;

  if not found then
    raise exception 'Household details changed concurrently while adding legacy member; reload and try again.'
      using errcode = '40001';
  end if;

  v_comp := public.compute_household_completeness(p_house_id);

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
    'details', pg_catalog.jsonb_build_object(
      'id', v_updated_details.id,
      'house_id', v_updated_details.house_id,
      'mahall_house_number', v_updated_details.mahall_house_number,
      'head_name', v_updated_details.head_name,
      'expected_member_count', v_updated_details.expected_member_count,
      'row_version', v_updated_details.row_version,
      'updated_at', v_updated_details.updated_at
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

revoke all on function public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)
  from public, anon, authenticated, service_role;

create or replace function public.staff_add_legacy_approved_head_member(
  p_staff_user_id uuid,
  p_house_id uuid,
  p_expected_details_row_version bigint,
  p_member_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return public.insert_legacy_approved_member_internal(
    p_staff_user_id,
    p_house_id,
    p_expected_details_row_version,
    p_member_payload,
    true
  );
end;
$$;

revoke all on function public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)
  from public, anon, authenticated;
grant execute on function public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)
  to service_role;

-- Strictly scoped staff-only RPC for adding verified non-Head family members
-- on an existing legacy Approved household while expected_member_count IS NULL.
-- Rejects relation = 'Head' and preserves approval state & existing records.
create or replace function public.staff_add_legacy_approved_family_member(
  p_staff_user_id uuid,
  p_house_id uuid,
  p_expected_details_row_version bigint,
  p_member_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return public.insert_legacy_approved_member_internal(
    p_staff_user_id,
    p_house_id,
    p_expected_details_row_version,
    p_member_payload,
    false
  );
end;
$$;

revoke all on function public.staff_add_legacy_approved_family_member(uuid, uuid, bigint, jsonb)
  from public, anon, authenticated;
grant execute on function public.staff_add_legacy_approved_family_member(uuid, uuid, bigint, jsonb)
  to service_role;

-- One-time legacy reconciliation for Pending OR Approved households with NULL expected_member_count.
-- Requires the Household Head member record to be registered first and preserves existing status/approval.
-- Note: 'default null' is retained on p_expected_details_row_version strictly for CREATE OR REPLACE
-- compatibility with 20261201143000; NULL or non-positive versions are rejected at entry (22023).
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
  v_head_count integer := 0;
  v_incomplete_members integer := 0;
  v_head_member record;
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

  -- Locks acquired by this function:
  --   1. public.committee_members (acting staff row FOR SHARE)
  --   2. acquire_household_mutation_locks(p_house_id) (771903 -> 2102 ->
  --      houses -> house_details -> members).
  -- Does NOT acquire (771902, 1); compatible without cycles with concurrent
  -- removal/deactivation RPCs (which acquire (771902, 1) -> committee_members
  -- -> [771903] -> [approvals]).
  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

  if not found or coalesce(v_staff.is_active, false) is false or
     v_staff.role not in ('admin', 'committee') then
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

  select m.id, m.full_name, m.gender
    into v_head_member
    from public.members as m
   where m.house_id = p_house_id
     and m.relation is not null
     and lower(pg_catalog.btrim(m.relation)) = 'head'
   limit 1;

  if pg_catalog.length(pg_catalog.btrim(coalesce(v_head_member.full_name, ''))) = 0 or
     v_head_member.gender is null or
     v_head_member.gender not in ('Male', 'Female', 'Other') then
    raise exception 'Complete the Household Head member record (Full Name and Gender) before reconciling expected member count.'
      using errcode = 'P0004';
  end if;

  if pg_catalog.btrim(coalesce(v_existing.head_name, '')) is distinct from
     pg_catalog.btrim(coalesce(v_head_member.full_name, '')) then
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
-- 7. Post-Migration Verification Assertions
-- ============================================================================
do $$
declare
  v_idx record;
  v_fn_snapshot record;
  v_fn_name text;
begin
  -- Postcheck 1: No Boolean Head columns added; unique normalized Head partial index exists & valid
  if exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid in ('public.members'::regclass, 'public.house_details'::regclass)
       and a.attname in ('is_head', 'is_household_head')
       and a.attnum > 0
       and not a.attisdropped
  ) then
    raise exception 'Postcondition failed: forbidden boolean head column found';
  end if;

  select i.indisunique, i.indisvalid, pg_catalog.pg_get_indexdef(c.oid) as indexdef
    into v_idx
    from pg_catalog.pg_class as c
    join pg_catalog.pg_index as i on i.indexrelid = c.oid
   where i.indrelid = 'public.members'::regclass
     and c.relname = 'idx_members_one_head_per_house';

  if not found or
     v_idx.indisunique is distinct from true or
     v_idx.indisvalid is distinct from true or
     v_idx.indexdef !~* 'using\s+btree\s+\(house_id\)\s+where\s+.*relation\s+is\s+not\s+null.*lower\([^)]*relation\)\)+\s*=\s*''head''' then
    raise exception 'Postcondition failed: idx_members_one_head_per_house partial unique index missing or invalid';
  end if;

  -- Postcheck 2: Existing household data rows and expected_member_count values preserved untouched
  if (select count(*) from public.houses) <> pg_catalog.current_setting('mahall_unified.pre_houses_count')::bigint or
     (select count(*) from public.house_details) <> pg_catalog.current_setting('mahall_unified.pre_details_count')::bigint or
     (select count(*) from public.members) <> pg_catalog.current_setting('mahall_unified.pre_members_count')::bigint or
     (select count(*) filter (where expected_member_count is not null) from public.house_details) <>
       pg_catalog.current_setting('mahall_unified.pre_non_null_expected')::bigint then
    raise exception 'Postcondition failed: existing household data or expected_member_count changed unexpectedly';
  end if;

  -- Postcheck 3: Function signatures, SECURITY DEFINER, empty search_path, and strict grants preserved
  foreach v_fn_name in array array[
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
    'public.delete_member_safely(uuid, uuid, bigint)',
    'public.submit_household_for_approval(uuid)'
  ] loop
    if not has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('public', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: incorrect EXECUTE privilege on authenticated RPC %', v_fn_name;
    end if;
  end loop;

  if has_function_privilege('service_role', 'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)', 'EXECUTE') or
     has_function_privilege('service_role', 'public.delete_member_safely(uuid, uuid, bigint)', 'EXECUTE') or
     has_function_privilege('service_role', 'public.submit_household_for_approval(uuid)', 'EXECUTE') then
    raise exception 'Postcondition failed: service_role privilege drift on owner RPCs';
  end if;

  foreach v_fn_name in array array[
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.staff_submit_household(uuid, uuid)',
    'public.staff_approve_household(uuid, uuid)',
    'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)',
    'public.staff_add_legacy_approved_family_member(uuid, uuid, bigint, jsonb)',
    'public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)'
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
    'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)'
  ] loop
    if has_function_privilege('public', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('service_role', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: internal helper % must not be externally executable', v_fn_name;
    end if;
  end loop;

  foreach v_fn_name in array array[
    'public.compute_household_completeness(uuid)',
    'public.apply_house_details_mutation(uuid, text, text, text, text, bigint, boolean, jsonb)',
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
    'public.delete_member_safely(uuid, uuid, bigint)',
    'public.submit_household_for_approval(uuid)',
    'public.staff_save_house_details(uuid, uuid, bigint, jsonb)',
    'public.staff_submit_household(uuid, uuid)',
    'public.staff_approve_household(uuid, uuid)',
    'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)',
    'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)',
    'public.staff_add_legacy_approved_family_member(uuid, uuid, bigint, jsonb)',
    'public.staff_reconcile_legacy_expected_member_count(uuid, uuid, integer, bigint)'
  ] loop
    select p.prosecdef, p.proconfig, p.proowner
      into v_fn_snapshot
      from pg_catalog.pg_proc as p
     where p.oid = v_fn_name::regprocedure;

    if not found or
       v_fn_snapshot.prosecdef is distinct from true or
       v_fn_snapshot.proconfig is null or
       not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) or
       v_fn_snapshot.proowner::text <> pg_catalog.current_setting('mahall_unified.pre_fn_owner') or
       v_fn_snapshot.proowner::text <> pg_catalog.current_setting('mahall_unified.pre_houses_owner') or
       not pg_catalog.pg_has_role(v_fn_snapshot.proowner, 'MEMBER') then
      raise exception 'Postcondition failed: function % ownership, SECURITY DEFINER, or search_path drifted', v_fn_name;
    end if;
  end loop;
end $$;

commit;
