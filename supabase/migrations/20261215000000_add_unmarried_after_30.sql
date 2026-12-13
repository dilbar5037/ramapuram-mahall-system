-- ============================================================================
-- Migration: 20261215000000_add_unmarried_after_30.sql
-- Description:
--   1. Adds nullable text column public.members(unmarried_after_30) with no
--      forced default and CHECK constraint members_unmarried_after_30_check
--      requiring NULL or one of ('Yes', 'No', 'Not Applicable').
--   2. Updates public.apply_member_update_internal(...), public.autosave_member(...),
--      and public.insert_legacy_approved_member_internal(...) (from
--      20261214120000_add_competitive_exam_training.sql) to accept, validate,
--      normalize, persist, and return unmarried_after_30, automatically clearing
--      unmarried_after_30 to NULL whenever resulting marital_status is not
--      one of ('single', 'divorced', 'widowed') (e.g. 'Married' or NULL).
--   3. Preserves all existing behavior (wants_competitive_exam_training,
--      education_status, education_details, occupation_details,
--      p_replace_existing_head, SECURITY DEFINER, empty search_path, ownership,
--      grants, idx_members_one_head_per_house, and row_version concurrency).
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
  v_apply_owner oid;
  v_autosave_owner oid;
  v_staff_update_owner oid;
  v_legacy_insert_owner oid;
  v_head_index_hash text;
  v_fn_name text;
  v_proc record;
begin
  if pg_catalog.to_regclass('public.houses') is null or
     pg_catalog.to_regclass('public.house_details') is null or
     pg_catalog.to_regclass('public.members') is null or
     pg_catalog.to_regclass('public.household_users') is null or
     pg_catalog.to_regclass('public.committee_members') is null then
    raise exception 'Preflight failed: required household or staff table is missing';
  end if;

  foreach v_fn_name in array array[
    'public.apply_member_update_internal(uuid, uuid, bigint, jsonb, jsonb, boolean)',
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb, boolean)',
    'public.staff_update_member_safely(uuid, uuid, uuid, bigint, jsonb)',
    'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean, boolean)'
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

  select p.proowner
    into v_apply_owner
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.apply_member_update_internal(uuid, uuid, bigint, jsonb, jsonb, boolean)');

  select p.proowner
    into v_autosave_owner
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.autosave_member(uuid, uuid, boolean, bigint, jsonb, boolean)');

  select p.proowner
    into v_staff_update_owner
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.staff_update_member_safely(uuid, uuid, uuid, bigint, jsonb)');

  select p.proowner
    into v_legacy_insert_owner
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean, boolean)');

  if v_apply_owner is null or
     v_autosave_owner is null or
     v_staff_update_owner is null or
     v_legacy_insert_owner is null or
     v_apply_owner <> v_autosave_owner or
     v_autosave_owner <> v_staff_update_owner or
     v_autosave_owner <> v_legacy_insert_owner then
    raise exception 'Preflight failed: established RPC ownership is missing or inconsistent';
  end if;

  select pg_catalog.md5(pg_catalog.pg_get_indexdef(i.indexrelid))
    into v_head_index_hash
    from pg_catalog.pg_index as i
   where i.indexrelid = pg_catalog.to_regclass('public.idx_members_one_head_per_house');

  if v_head_index_hash is null then
    raise exception 'Preflight failed: idx_members_one_head_per_house index is missing';
  end if;

  select count(*) into v_houses_count from public.houses;
  select count(*) into v_details_count from public.house_details;
  select count(*) into v_members_count from public.members;

  perform pg_catalog.set_config('mahall_unmarried_after_30.pre_owner_oid', v_autosave_owner::text, true);
  perform pg_catalog.set_config('mahall_unmarried_after_30.pre_houses_count', v_houses_count::text, true);
  perform pg_catalog.set_config('mahall_unmarried_after_30.pre_details_count', v_details_count::text, true);
  perform pg_catalog.set_config('mahall_unmarried_after_30.pre_members_count', v_members_count::text, true);
  perform pg_catalog.set_config('mahall_unmarried_after_30.head_index_hash', v_head_index_hash, true);
end;
$preconditions$;

-- ============================================================================
-- 2. Add nullable text column public.members(unmarried_after_30) + CHECK
-- ============================================================================
alter table public.members
  add column if not exists unmarried_after_30 text;

alter table public.members
  drop constraint if exists members_unmarried_after_30_check;

alter table public.members
  add constraint members_unmarried_after_30_check
  check (
    unmarried_after_30 is null
    or unmarried_after_30 in ('Yes', 'No', 'Not Applicable')
  );

-- ============================================================================
-- 3. Update public.apply_member_update_internal(...)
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
  v_unmarried_after_30 text := null;
  v_education text := null;
  v_education_details text := null;
  v_education_status text := null;
  v_occupation text := null;
  v_occupation_details text := null;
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
  v_wants_competitive_exam_training boolean := null;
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
      'unmarried_after_30',
      'education',
      'education_details',
      'education_status',
      'occupation',
      'occupation_details',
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
      'wants_competitive_exam_training',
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
  v_unmarried_after_30 := v_existing.unmarried_after_30;
  v_education := v_existing.education;
  v_education_details := v_existing.education_details;
  v_education_status := v_existing.education_status;
  v_occupation := v_existing.occupation;
  v_occupation_details := v_existing.occupation_details;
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
  v_wants_competitive_exam_training := v_existing.wants_competitive_exam_training;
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

  if p_updates ? 'unmarried_after_30' then
    v_val := p_updates -> 'unmarried_after_30';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_unmarried_after_30 := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Yes', 'No', 'Not Applicable') then
        raise exception 'Invalid unmarried_after_30: must be Yes, No, or Not Applicable' using errcode = '22023';
      end if;
      v_unmarried_after_30 := v_str;
    else
      raise exception 'unmarried_after_30 must be a string or null' using errcode = '22023';
    end if;
  end if;

  if pg_catalog.lower(pg_catalog.btrim(coalesce(v_marital_status, '')))
     not in ('single', 'divorced', 'widowed') then
    v_unmarried_after_30 := null;
  end if;

  if p_updates ? 'education' then
    v_val := p_updates -> 'education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_education is not null and pg_catalog.length(v_education) > 300 then
        raise exception 'Education must not exceed 300 characters' using errcode = '22023';
      end if;
      if v_education is not null and pg_catalog.lower(v_education) = 'others' then
        v_education := 'Others';
      elsif v_education is not null and pg_catalog.lower(v_education) = 'nil' then
        v_education := 'NIL';
      end if;
    else
      raise exception 'education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'education_details' then
    v_val := p_updates -> 'education_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_education_details is not null and pg_catalog.char_length(v_education_details) > 100 then
        raise exception 'Education details must not exceed 100 characters' using errcode = '22023';
      end if;
    else
      raise exception 'education_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'education_status' then
    v_val := p_updates -> 'education_status';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education_status := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Currently Studying', 'Completed / Passed Out') then
        raise exception 'Invalid education_status' using errcode = '22023';
      end if;
      v_education_status := v_str;
    else
      raise exception 'education_status must be a string or null' using errcode = '22023';
    end if;
  end if;

  if v_education is null or pg_catalog.lower(pg_catalog.btrim(v_education)) = 'nil' then
    v_education_status := null;
    v_education_details := null;
  elsif pg_catalog.lower(pg_catalog.btrim(v_education)) = 'others'
    and (p_updates ? 'education' or p_updates ? 'education_details')
    and v_education_details is null then
    raise exception 'Please specify the education or course when Education is Others'
      using errcode = '22023';
  end if;

  if p_updates ? 'occupation' then
    v_val := p_updates -> 'occupation';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_occupation is not null and pg_catalog.length(v_occupation) > 300 then
        raise exception 'Occupation must not exceed 300 characters' using errcode = '22023';
      end if;
      if v_occupation is not null then
        v_occupation := case pg_catalog.lower(v_occupation)
          when 'coolie' then 'Coolie'
          when 'abroad' then 'Abroad'
          when 'government' then 'Government'
          when 'semi-government' then 'Semi-Government'
          when 'business' then 'Business'
          when 'private' then 'Private'
          when 'others' then 'Others'
          when 'nil' then 'NIL'
          else v_occupation
        end;
      end if;
    else
      raise exception 'occupation must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_updates ? 'occupation_details' then
    v_val := p_updates -> 'occupation_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_occupation_details is not null and pg_catalog.char_length(v_occupation_details) > 100 then
        raise exception 'Occupation details must not exceed 100 characters' using errcode = '22023';
      end if;
    else
      raise exception 'occupation_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if v_education_status = 'Currently Studying' then
    v_occupation := null;
    v_occupation_details := null;
  elsif v_occupation is null or pg_catalog.lower(pg_catalog.btrim(v_occupation)) = 'nil' then
    v_occupation_details := null;
  elsif pg_catalog.lower(pg_catalog.btrim(v_occupation)) = 'others'
    and (p_updates ? 'occupation' or p_updates ? 'occupation_details')
    and v_occupation_details is null then
    raise exception 'Please specify the occupation or job details when Occupation is Others'
      using errcode = '22023';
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

  if p_updates ? 'wants_competitive_exam_training' then
    v_val := p_updates -> 'wants_competitive_exam_training';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'wants_competitive_exam_training must be boolean or null' using errcode = '22023';
    end if;
    v_wants_competitive_exam_training := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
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
         unmarried_after_30 = v_unmarried_after_30,
         education = v_education,
         education_details = v_education_details,
         education_status = v_education_status,
         occupation = v_occupation,
         occupation_details = v_occupation_details,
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
         wants_competitive_exam_training = v_wants_competitive_exam_training,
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
      'unmarried_after_30', v_saved.unmarried_after_30,
      'education', v_saved.education,
      'education_details', v_saved.education_details,
      'education_status', v_saved.education_status,
      'occupation', v_saved.occupation,
      'occupation_details', v_saved.occupation_details,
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
      'wants_competitive_exam_training', v_saved.wants_competitive_exam_training,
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
-- 4. Update public.autosave_member(6-arg)
-- ============================================================================
create or replace function public.autosave_member(
  p_house_id uuid,
  p_member_id uuid,
  p_is_update boolean,
  p_expected_row_version bigint default null,
  p_payload jsonb default '{}'::jsonb,
  p_replace_existing_head boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller_uid uuid := auth.uid();
  v_replace_head boolean := coalesce(p_replace_existing_head, false);
  v_locks jsonb;
  v_owner_uid text;
  v_house_status text;
  v_is_draft boolean := false;
  v_key text;
  v_val jsonb;
  v_str text;
  v_other_member_house uuid;
  v_existing_head_id uuid := null;
  v_existing_hea_id uuid := null;
  v_hd_id uuid := null;
  v_hd_head_name text := null;
  v_hd_ward text := null;
  v_hd_locality text := null;
  v_official_ward text := null;
  v_official_locality text := null;
  v_has_hd boolean := false;
  v_will_be_head boolean := false;
  v_today date;
  v_calc_age integer := null;
  v_full_name text := null;
  v_gender text := null;
  v_dob date := null;
  v_age integer := null;
  v_relation text := null;
  v_marital_status text := null;
  v_unmarried_after_30 text := null;
  v_education text := null;
  v_education_details text := null;
  v_education_status text := null;
  v_occupation text := null;
  v_occupation_details text := null;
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
  v_wants_competitive_exam_training boolean := null;
  v_remarks text := null;
  v_saved public.members%rowtype;
  v_mutation jsonb;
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
    if v_replace_head then
      raise exception 'p_replace_existing_head is only supported when adding a new Household Head record.'
        using errcode = '22023';
    end if;

    v_mutation := public.apply_member_update_internal(
      p_house_id,
      p_member_id,
      p_expected_row_version,
      p_payload,
      v_locks,
      false
    );
    v_eval := public.evaluate_and_apply_household_completion(p_house_id);

    return pg_catalog.jsonb_build_object(
      'member', v_mutation -> 'member',
      'details_row_version', v_mutation -> 'details_row_version',
      'household_status', v_eval ->> 'household_status',
      'previous_status', v_eval ->> 'previous_status',
      'is_approved', coalesce((v_eval ->> 'is_approved')::boolean, false),
      'transitioned_to_pending', coalesce((v_eval ->> 'transitioned_to_pending')::boolean, false),
      'completeness', v_eval -> 'completeness'
    );
  end if;

  -- INSERT path: validate keys & preserve single-Head + explicit replacement rules
  for v_key in select k from pg_catalog.jsonb_object_keys(p_payload) as k loop
    if v_key not in (
      'full_name',
      'gender',
      'date_of_birth',
      'age',
      'relation',
      'marital_status',
      'unmarried_after_30',
      'education',
      'education_details',
      'education_status',
      'occupation',
      'occupation_details',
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
      'wants_competitive_exam_training',
      'remarks'
    ) then
      raise exception 'Field % is protected or not editable', v_key
        using errcode = '22023';
    end if;
  end loop;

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

  select m.id
    into v_existing_head_id
    from public.members as m
   where m.house_id = p_house_id
     and m.relation is not null
     and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head'
   limit 1;

  select m.id
    into v_existing_hea_id
    from public.members as m
   where m.house_id = p_house_id
     and m.relation is not null
     and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'hea'
   limit 1;

  select hd.id, hd.head_name, hd.mahall_ward_number, hd.locality
    into v_hd_id, v_hd_head_name, v_hd_ward, v_hd_locality
    from public.house_details as hd
   where hd.house_id = p_house_id
   limit 1;
  v_has_hd := found;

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

  v_today := (pg_catalog.timezone('Asia/Kolkata', pg_catalog.now()))::date;
  if v_dob is not null then
    if v_dob > v_today then
      raise exception 'Date of birth cannot be in the future' using errcode = '22023';
    end if;
    v_calc_age := pg_catalog.date_part('year', pg_catalog.age(v_today, v_dob))::integer;
    if v_calc_age < 0 or v_calc_age > 130 then
      raise exception 'Age must be a whole number from 0 to 130' using errcode = '22023';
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
    if v_relation is not null and pg_catalog.lower(pg_catalog.btrim(v_relation)) = 'hea' then
      raise exception 'Relationship cannot be incomplete value "hea". Enter a full family relationship or Household Head.'
        using errcode = '22023';
    end if;
    if v_relation is not null and pg_catalog.lower(v_relation) = 'head' then
      v_relation := 'Head';
    end if;
  end if;

  v_will_be_head :=
    v_relation is not null
    and pg_catalog.lower(pg_catalog.btrim(v_relation)) = 'head';

  if v_replace_head and not v_will_be_head then
    raise exception 'p_replace_existing_head is only valid when adding a Household Head.'
      using errcode = '22023';
  end if;

  if v_will_be_head then
    if v_existing_hea_id is not null then
      raise exception 'Legacy incomplete Head ("hea") record exists for this household. Designate or resolve that member before adding another Household Head.'
        using errcode = 'P0004';
    end if;
    if v_existing_head_id is not null and not v_replace_head then
      raise exception 'HEAD_ALREADY_EXISTS: A Household Head record already exists for this household.'
        using errcode = 'P0004';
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

  if p_payload ? 'unmarried_after_30' then
    v_val := p_payload -> 'unmarried_after_30';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_unmarried_after_30 := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Yes', 'No', 'Not Applicable') then
        raise exception 'Invalid unmarried_after_30: must be Yes, No, or Not Applicable' using errcode = '22023';
      end if;
      v_unmarried_after_30 := v_str;
    else
      raise exception 'unmarried_after_30 must be a string or null' using errcode = '22023';
    end if;
  end if;

  if pg_catalog.lower(pg_catalog.btrim(coalesce(v_marital_status, '')))
     not in ('single', 'divorced', 'widowed') then
    v_unmarried_after_30 := null;
  end if;

  if p_payload ? 'education' then
    v_val := p_payload -> 'education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_education is not null and pg_catalog.length(v_education) > 300 then
        raise exception 'Education must not exceed 300 characters' using errcode = '22023';
      end if;
      if v_education is not null and pg_catalog.lower(v_education) = 'others' then
        v_education := 'Others';
      elsif v_education is not null and pg_catalog.lower(v_education) = 'nil' then
        v_education := 'NIL';
      end if;
    else
      raise exception 'education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'education_details' then
    v_val := p_payload -> 'education_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_education_details is not null and pg_catalog.char_length(v_education_details) > 100 then
        raise exception 'Education details must not exceed 100 characters' using errcode = '22023';
      end if;
    else
      raise exception 'education_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'education_status' then
    v_val := p_payload -> 'education_status';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education_status := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Currently Studying', 'Completed / Passed Out') then
        raise exception 'Invalid education_status' using errcode = '22023';
      end if;
      v_education_status := v_str;
    else
      raise exception 'education_status must be a string or null' using errcode = '22023';
    end if;
  end if;

  if v_education is null or pg_catalog.lower(pg_catalog.btrim(v_education)) = 'nil' then
    v_education_status := null;
    v_education_details := null;
  elsif pg_catalog.lower(pg_catalog.btrim(v_education)) = 'others'
    and v_education_details is null then
    raise exception 'Please specify the education or course when Education is Others'
      using errcode = '22023';
  end if;

  if p_payload ? 'occupation' then
    v_val := p_payload -> 'occupation';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_occupation is not null and pg_catalog.length(v_occupation) > 300 then
        raise exception 'Occupation must not exceed 300 characters' using errcode = '22023';
      end if;
      if v_occupation is not null then
        v_occupation := case pg_catalog.lower(v_occupation)
          when 'coolie' then 'Coolie'
          when 'abroad' then 'Abroad'
          when 'government' then 'Government'
          when 'semi-government' then 'Semi-Government'
          when 'business' then 'Business'
          when 'private' then 'Private'
          when 'others' then 'Others'
          when 'nil' then 'NIL'
          else v_occupation
        end;
      end if;
    else
      raise exception 'occupation must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_payload ? 'occupation_details' then
    v_val := p_payload -> 'occupation_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_occupation_details is not null and pg_catalog.char_length(v_occupation_details) > 100 then
        raise exception 'Occupation details must not exceed 100 characters' using errcode = '22023';
      end if;
    else
      raise exception 'occupation_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if v_education_status = 'Currently Studying' then
    v_occupation := null;
    v_occupation_details := null;
  elsif v_occupation is null or pg_catalog.lower(pg_catalog.btrim(v_occupation)) = 'nil' then
    v_occupation_details := null;
  elsif pg_catalog.lower(pg_catalog.btrim(v_occupation)) = 'others'
    and v_occupation_details is null then
    raise exception 'Please specify the occupation or job details when Occupation is Others'
      using errcode = '22023';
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

  if v_has_other_health is not true then
    v_other_health_details := null;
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

  if p_payload ? 'wants_competitive_exam_training' then
    v_val := p_payload -> 'wants_competitive_exam_training';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'wants_competitive_exam_training must be boolean or null' using errcode = '22023';
    end if;
    v_wants_competitive_exam_training := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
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

  if v_replace_head and pg_catalog.length(pg_catalog.btrim(coalesce(v_full_name, ''))) = 0 then
    raise exception 'New Household Head full name is required when replacing the existing Head.'
      using errcode = '22023';
  end if;

  if v_will_be_head and pg_catalog.length(pg_catalog.btrim(coalesce(v_full_name, ''))) = 0 then
    if v_has_hd and pg_catalog.length(pg_catalog.btrim(coalesce(v_hd_head_name, ''))) > 0 then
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

  -- Permanent replacement: delete existing Head row(s) after all incoming Head validations pass
  if v_will_be_head and v_existing_head_id is not null and v_replace_head then
    if v_has_hd and v_hd_head_name is not null then
      v_official_ward := nullif(pg_catalog.btrim(coalesce(v_locks ->> 'mahall_ward_number', '')), '');
      v_official_locality := nullif(pg_catalog.btrim(coalesce(v_locks ->> 'locality', '')), '');
      if (v_hd_ward is not null and v_official_ward is distinct from nullif(pg_catalog.btrim(v_hd_ward), '')) or
         (v_hd_locality is not null and v_official_locality is distinct from nullif(pg_catalog.btrim(v_hd_locality), '')) then
        update public.houses as h
           set mahall_ward_number = coalesce(nullif(pg_catalog.btrim(v_hd_ward), ''), h.mahall_ward_number),
               locality = coalesce(nullif(pg_catalog.btrim(v_hd_locality), ''), h.locality)
         where h.id = p_house_id;
        select h.mahall_ward_number, h.locality
          into v_official_ward, v_official_locality
          from public.houses as h
         where h.id = p_house_id;
        v_locks := v_locks || pg_catalog.jsonb_build_object(
          'mahall_ward_number', v_official_ward,
          'locality', v_official_locality
        );
      end if;

      update public.house_details
         set head_name = null
       where id = v_hd_id
         and house_id = p_house_id
      returning row_version into v_details_row_version;
      v_hd_head_name := null;
    end if;

    delete from public.members as m
     where m.house_id = p_house_id
       and m.relation is not null
       and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head';
  end if;

  insert into public.members (
    id,
    house_id,
    full_name,
    gender,
    date_of_birth,
    age,
    relation,
    marital_status,
    unmarried_after_30,
    education,
    education_details,
    education_status,
    occupation,
    occupation_details,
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
    wants_competitive_exam_training,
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
    v_unmarried_after_30,
    v_education,
    v_education_details,
    v_education_status,
    v_occupation,
    v_occupation_details,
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
    v_wants_competitive_exam_training,
    v_remarks
  )
  returning * into v_saved;

  if not v_is_draft then
    update public.house_details
       set expected_member_count = greatest(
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

  if v_saved.relation is not null and pg_catalog.lower(pg_catalog.btrim(v_saved.relation)) = 'head' then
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
      v_official_ward := nullif(pg_catalog.btrim(coalesce(v_locks ->> 'mahall_ward_number', '')), '');
      v_official_locality := nullif(pg_catalog.btrim(coalesce(v_locks ->> 'locality', '')), '');
      if (v_hd_ward is not null and v_official_ward is distinct from nullif(pg_catalog.btrim(v_hd_ward), '')) or
         (v_hd_locality is not null and v_official_locality is distinct from nullif(pg_catalog.btrim(v_hd_locality), '')) then
        update public.houses as h
           set mahall_ward_number = coalesce(nullif(pg_catalog.btrim(v_hd_ward), ''), h.mahall_ward_number),
               locality = coalesce(nullif(pg_catalog.btrim(v_hd_locality), ''), h.locality)
         where h.id = p_house_id;
      end if;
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
      'marital_status', v_saved.marital_status,
      'unmarried_after_30', v_saved.unmarried_after_30,
      'education', v_saved.education,
      'education_details', v_saved.education_details,
      'education_status', v_saved.education_status,
      'occupation', v_saved.occupation,
      'occupation_details', v_saved.occupation_details,
      'wants_competitive_exam_training', v_saved.wants_competitive_exam_training,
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

revoke all on function public.autosave_member(uuid, uuid, boolean, bigint, jsonb, boolean)
  from public, anon, service_role;
grant execute on function public.autosave_member(uuid, uuid, boolean, bigint, jsonb, boolean)
  to authenticated;

-- ============================================================================
-- 5. Update public.insert_legacy_approved_member_internal(6-arg)
-- ============================================================================
create or replace function public.insert_legacy_approved_member_internal(
  p_staff_user_id uuid,
  p_house_id uuid,
  p_expected_details_row_version bigint,
  p_member_payload jsonb,
  p_require_head boolean,
  p_replace_existing_head boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_replace_head boolean := coalesce(p_replace_existing_head, false);
  v_staff record;
  v_locks jsonb;
  v_house_status text;
  v_is_approved boolean;
  v_existing_details public.house_details%rowtype;
  v_updated_details public.house_details%rowtype;
  v_has_existing_head boolean := false;
  v_key text;
  v_val jsonb;
  v_str text;
  v_full_name text := null;
  v_gender text := null;
  v_dob date := null;
  v_age integer := null;
  v_relation text := null;
  v_marital_status text := null;
  v_unmarried_after_30 text := null;
  v_education text := null;
  v_education_details text := null;
  v_education_status text := null;
  v_occupation text := null;
  v_occupation_details text := null;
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
  v_wants_competitive_exam_training boolean := null;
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

  if v_replace_head and not coalesce(p_require_head, false) then
    raise exception 'p_replace_existing_head is only supported when adding a Household Head.'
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
      'unmarried_after_30',
      'education',
      'education_details',
      'education_status',
      'occupation',
      'occupation_details',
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
      'wants_competitive_exam_training',
      'remarks'
    ) then
      raise exception 'Field % is protected or not editable', v_key
        using errcode = '22023';
    end if;
  end loop;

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
    select exists (
      select 1
        from public.members as m
       where m.house_id = p_house_id
         and m.relation is not null
         and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head'
    ) into v_has_existing_head;

    if v_has_existing_head and not v_replace_head then
      raise exception 'HEAD_ALREADY_EXISTS: This household already has a designated Household Head member record.'
        using errcode = 'P0004';
    end if;

    if exists (
      select 1
        from public.members as m
       where m.house_id = p_house_id
         and m.relation is not null
         and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'hea'
    ) then
      raise exception 'Legacy incomplete Head ("hea") record exists for this household. Resolve or designate that member instead of adding another Household Head.'
        using errcode = 'P0004';
    end if;

    if p_member_payload ? 'relation' then
      v_val := p_member_payload -> 'relation';
      if pg_catalog.jsonb_typeof(v_val) <> 'string' then
        raise exception 'Relation must be Head' using errcode = '22023';
      end if;
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is null or pg_catalog.lower(v_str) <> 'head' then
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
    if pg_catalog.lower(v_relation) = 'head' then
      raise exception 'Relation cannot be Head here. Use the dedicated Household Head operation instead.'
        using errcode = '22023';
    end if;
    if pg_catalog.lower(v_relation) = 'hea' then
      raise exception 'Relation cannot be incomplete value "hea". Enter a full family relationship instead.'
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

  if p_member_payload ? 'unmarried_after_30' then
    v_val := p_member_payload -> 'unmarried_after_30';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_unmarried_after_30 := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Yes', 'No', 'Not Applicable') then
        raise exception 'Invalid unmarried_after_30: must be Yes, No, or Not Applicable' using errcode = '22023';
      end if;
      v_unmarried_after_30 := v_str;
    else
      raise exception 'unmarried_after_30 must be a string or null' using errcode = '22023';
    end if;
  end if;

  if pg_catalog.lower(pg_catalog.btrim(coalesce(v_marital_status, '')))
     not in ('single', 'divorced', 'widowed') then
    v_unmarried_after_30 := null;
  end if;

  if p_member_payload ? 'education' then
    v_val := p_member_payload -> 'education';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_education is not null and pg_catalog.length(v_education) > 300 then
        raise exception 'Education must not exceed 300 characters' using errcode = '22023';
      end if;
      if v_education is not null and pg_catalog.lower(v_education) = 'others' then
        v_education := 'Others';
      elsif v_education is not null and pg_catalog.lower(v_education) = 'nil' then
        v_education := 'NIL';
      end if;
    else
      raise exception 'education must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_member_payload ? 'education_details' then
    v_val := p_member_payload -> 'education_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_education_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_education_details is not null and pg_catalog.char_length(v_education_details) > 100 then
        raise exception 'Education details must not exceed 100 characters' using errcode = '22023';
      end if;
    else
      raise exception 'education_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_member_payload ? 'education_status' then
    v_val := p_member_payload -> 'education_status';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_education_status := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_str := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_str is not null and v_str not in ('Currently Studying', 'Completed / Passed Out') then
        raise exception 'Invalid education_status' using errcode = '22023';
      end if;
      v_education_status := v_str;
    else
      raise exception 'education_status must be a string or null' using errcode = '22023';
    end if;
  end if;

  if v_education is null or pg_catalog.lower(pg_catalog.btrim(v_education)) = 'nil' then
    v_education_status := null;
    v_education_details := null;
  elsif pg_catalog.lower(pg_catalog.btrim(v_education)) = 'others'
    and v_education_details is null then
    raise exception 'Please specify the education or course when Education is Others'
      using errcode = '22023';
  end if;

  if p_member_payload ? 'occupation' then
    v_val := p_member_payload -> 'occupation';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_occupation is not null and pg_catalog.length(v_occupation) > 300 then
        raise exception 'Occupation must not exceed 300 characters' using errcode = '22023';
      end if;
      if v_occupation is not null then
        v_occupation := case pg_catalog.lower(v_occupation)
          when 'coolie' then 'Coolie'
          when 'abroad' then 'Abroad'
          when 'government' then 'Government'
          when 'semi-government' then 'Semi-Government'
          when 'business' then 'Business'
          when 'private' then 'Private'
          when 'others' then 'Others'
          when 'nil' then 'NIL'
          else v_occupation
        end;
      end if;
    else
      raise exception 'occupation must be a string or null' using errcode = '22023';
    end if;
  end if;

  if p_member_payload ? 'occupation_details' then
    v_val := p_member_payload -> 'occupation_details';
    if pg_catalog.jsonb_typeof(v_val) = 'null' then
      v_occupation_details := null;
    elsif pg_catalog.jsonb_typeof(v_val) = 'string' then
      v_occupation_details := nullif(pg_catalog.btrim(v_val #>> '{}'), '');
      if v_occupation_details is not null and pg_catalog.char_length(v_occupation_details) > 100 then
        raise exception 'Occupation details must not exceed 100 characters' using errcode = '22023';
      end if;
    else
      raise exception 'occupation_details must be a string or null' using errcode = '22023';
    end if;
  end if;

  if v_education_status = 'Currently Studying' then
    v_occupation := null;
    v_occupation_details := null;
  elsif v_occupation is null or pg_catalog.lower(pg_catalog.btrim(v_occupation)) = 'nil' then
    v_occupation_details := null;
  elsif pg_catalog.lower(pg_catalog.btrim(v_occupation)) = 'others'
    and v_occupation_details is null then
    raise exception 'Please specify the occupation or job details when Occupation is Others'
      using errcode = '22023';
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

  if p_member_payload ? 'wants_competitive_exam_training' then
    v_val := p_member_payload -> 'wants_competitive_exam_training';
    if pg_catalog.jsonb_typeof(v_val) not in ('null', 'boolean') then
      raise exception 'wants_competitive_exam_training must be boolean or null' using errcode = '22023';
    end if;
    v_wants_competitive_exam_training := case when pg_catalog.jsonb_typeof(v_val) = 'boolean' then (v_val #>> '{}')::boolean else null end;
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

  if p_require_head and v_has_existing_head and v_replace_head then
    delete from public.members as m
     where m.house_id = p_house_id
       and m.relation is not null
       and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head';
  end if;

  insert into public.members (
    house_id,
    full_name,
    gender,
    date_of_birth,
    age,
    relation,
    marital_status,
    unmarried_after_30,
    education,
    education_details,
    education_status,
    occupation,
    occupation_details,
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
    wants_competitive_exam_training,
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
    v_unmarried_after_30,
    v_education,
    v_education_details,
    v_education_status,
    v_occupation,
    v_occupation_details,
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
    v_wants_competitive_exam_training,
    v_remarks
  )
  returning * into v_saved;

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
      'marital_status', v_saved.marital_status,
      'unmarried_after_30', v_saved.unmarried_after_30,
      'education', v_saved.education,
      'education_details', v_saved.education_details,
      'education_status', v_saved.education_status,
      'occupation', v_saved.occupation,
      'occupation_details', v_saved.occupation_details,
      'wants_competitive_exam_training', v_saved.wants_competitive_exam_training,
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

revoke all on function public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean, boolean)
  from public, anon, authenticated, service_role;

-- ============================================================================
-- 6. Ownership Alignment & Post-Migration Assertions
-- ============================================================================
do $ownership_and_postconditions$
declare
  v_owner_oid oid;
  v_owner_name text;
  v_fn_name text;
  v_proc record;
  v_bad_keyword_calls bigint;
  v_hash text;
begin
  v_owner_oid := pg_catalog.current_setting('mahall_unmarried_after_30.pre_owner_oid')::oid;
  v_owner_name := pg_catalog.pg_get_userbyid(v_owner_oid);

  if v_owner_name is null then
    raise exception 'Could not determine established RPC owner name';
  end if;

  execute pg_catalog.format(
    'alter function public.apply_member_update_internal(uuid, uuid, bigint, jsonb, jsonb, boolean) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.autosave_member(uuid, uuid, boolean, bigint, jsonb, boolean) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean, boolean) owner to %I',
    v_owner_name
  );

  if (select count(*) from public.houses) <> pg_catalog.current_setting('mahall_unmarried_after_30.pre_houses_count')::bigint or
     (select count(*) from public.house_details) <> pg_catalog.current_setting('mahall_unmarried_after_30.pre_details_count')::bigint or
     (select count(*) from public.members) <> pg_catalog.current_setting('mahall_unmarried_after_30.pre_members_count')::bigint then
    raise exception 'Postcondition failed: existing household or member row counts changed unexpectedly';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.members'::regclass
       and a.attname = 'unmarried_after_30'
       and not a.attisdropped
       and a.atttypid = 'text'::regtype
       and not a.attnotnull
  ) then
    raise exception 'Postcondition failed: public.members(unmarried_after_30) nullable text column is missing';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
     where c.conrelid = 'public.members'::regclass
       and c.conname = 'members_unmarried_after_30_check'
       and c.contype = 'c'
       and c.convalidated
  ) then
    raise exception 'Postcondition failed: members_unmarried_after_30_check constraint is missing or not validated';
  end if;

  if not has_column_privilege('authenticated', 'public.members', 'unmarried_after_30', 'SELECT') or
     has_column_privilege('authenticated', 'public.members', 'unmarried_after_30', 'INSERT') or
     has_column_privilege('authenticated', 'public.members', 'unmarried_after_30', 'UPDATE') or
     has_table_privilege('anon', 'public.members', 'SELECT') then
    raise exception 'Postcondition failed: column privilege configuration invalid on public.members(unmarried_after_30)';
  end if;

  foreach v_fn_name in array array[
    'public.apply_member_update_internal(uuid, uuid, bigint, jsonb, jsonb, boolean)',
    'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean, boolean)'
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

  v_fn_name := 'public.autosave_member(uuid, uuid, boolean, bigint, jsonb, boolean)';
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
     not has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
     has_function_privilege('public', v_fn_name, 'EXECUTE') or
     has_function_privilege('anon', v_fn_name, 'EXECUTE') or
     has_function_privilege('service_role', v_fn_name, 'EXECUTE') then
    raise exception 'Postcondition failed: autosave_member grants or security configuration invalid';
  end if;

  v_fn_name := 'public.staff_update_member_safely(uuid, uuid, uuid, bigint, jsonb)';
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
     not has_function_privilege('service_role', v_fn_name, 'EXECUTE') or
     has_function_privilege('public', v_fn_name, 'EXECUTE') or
     has_function_privilege('anon', v_fn_name, 'EXECUTE') or
     has_function_privilege('authenticated', v_fn_name, 'EXECUTE') then
    raise exception 'Postcondition failed: staff_update_member_safely grants or security configuration invalid';
  end if;

  select count(*)
    into v_bad_keyword_calls
    from pg_catalog.pg_proc as p
    join pg_catalog.pg_namespace as n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.prosrc ~* 'pg_catalog\s*\.\s*(greatest|least|position)\s*\(';
  if v_bad_keyword_calls > 0 then
    raise exception 'Postcondition failed: invalid pg_catalog-qualified SQL keyword expression detected';
  end if;

  select pg_catalog.md5(pg_catalog.pg_get_indexdef(i.indexrelid))
    into v_hash
    from pg_catalog.pg_index as i
   where i.indexrelid = pg_catalog.to_regclass('public.idx_members_one_head_per_house');
  if v_hash is distinct from pg_catalog.current_setting('mahall_unmarried_after_30.head_index_hash') then
    raise exception 'Postcondition failed: idx_members_one_head_per_house was modified unexpectedly';
  end if;
end;
$ownership_and_postconditions$;

commit;
