-- ============================================================================
-- Migration: 20261209220000_first_head_designation_and_legacy_hea.sql
-- Description: Extends atomic Household Head management so residents and
--              authorized staff can:
--              1. Designate the first Household Head (existing member or newly
--                 inserted member) across draft, pending, and approved statuses
--                 when no Head exists, without requiring a prior Head relation.
--              2. Safely handle legacy truncated "hea" relation records without
--                 silently overwriting ambiguous Head data or creating a 2nd Head.
--              3. Preserve subsequent Head transfers, demotion-before-promotion,
--                 expected_member_count, audit immutability, RLS, and locks.
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- ============================================================================
-- 1. Preflight Verification & Snapshots
-- ============================================================================
do $preconditions$
declare
  v_houses_count bigint;
  v_details_count bigint;
  v_members_count bigint;
  v_non_null_expected bigint;
  v_owner_oid oid;
  v_fn_name text;
  v_proc record;
  v_hash text;
begin
  if pg_catalog.to_regclass('public.houses') is null or
     pg_catalog.to_regclass('public.house_details') is null or
     pg_catalog.to_regclass('public.members') is null or
     pg_catalog.to_regclass('public.household_users') is null or
     pg_catalog.to_regclass('public.committee_members') is null or
     pg_catalog.to_regclass('public.household_head_transfer_audit') is null then
    raise exception 'Preflight failed: required table is missing';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_index as i
      join pg_catalog.pg_class as ic on ic.oid = i.indexrelid
      join pg_catalog.pg_namespace as ns on ns.oid = ic.relnamespace
     where i.indrelid = 'public.members'::regclass
       and ns.nspname = 'public'
       and ic.relname = 'idx_members_one_head_per_house'
       and i.indisunique
       and i.indisvalid
       and i.indimmediate
  ) then
    raise exception 'Preflight failed: idx_members_one_head_per_house unique index is missing or invalid';
  end if;

  foreach v_fn_name in array array[
    'public.acquire_household_mutation_locks(uuid)',
    'public.compute_household_completeness(uuid)',
    'public.evaluate_and_apply_household_completion(uuid)',
    'public.get_authenticated_household_id()',
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
    'public.delete_member_safely(uuid, uuid, bigint)',
    'public.transfer_household_head_internal(uuid, text, uuid, uuid, uuid, text, bigint, bigint, bigint, text)',
    'public.transfer_household_head(uuid, uuid, uuid, text, bigint, bigint, bigint, text)',
    'public.staff_transfer_household_head(uuid, uuid, uuid, uuid, text, bigint, bigint, bigint, text)',
    'public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)'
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
    into v_owner_oid
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.transfer_household_head_internal(uuid, text, uuid, uuid, uuid, text, bigint, bigint, bigint, text)'
   );

  if v_owner_oid is null then
    raise exception 'Preflight failed: could not resolve RPC owner';
  end if;

  select count(*) into v_houses_count from public.houses;
  select count(*) into v_details_count from public.house_details;
  select count(*) into v_members_count from public.members;
  select count(*) filter (where expected_member_count is not null)
    into v_non_null_expected
    from public.house_details;

  perform pg_catalog.set_config('mahall_first_head.pre_houses_count', v_houses_count::text, true);
  perform pg_catalog.set_config('mahall_first_head.pre_details_count', v_details_count::text, true);
  perform pg_catalog.set_config('mahall_first_head.pre_members_count', v_members_count::text, true);
  perform pg_catalog.set_config('mahall_first_head.pre_non_null_expected', v_non_null_expected::text, true);
  perform pg_catalog.set_config('mahall_first_head.pre_owner_oid', v_owner_oid::text, true);

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.delete_member_safely(uuid, uuid, bigint)');
  perform pg_catalog.set_config('mahall_first_head.delete_member_hash', v_hash, true);

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)');
  perform pg_catalog.set_config('mahall_first_head.staff_designate_hash', v_hash, true);

  select pg_catalog.md5(pg_catalog.pg_get_indexdef(i.indexrelid))
    into v_hash
    from pg_catalog.pg_index as i
   where i.indexrelid = pg_catalog.to_regclass('public.idx_members_one_head_per_house');
  perform pg_catalog.set_config('mahall_first_head.head_index_hash', v_hash, true);
end;
$preconditions$;

-- ============================================================================
-- 2. Extend public.household_head_transfer_audit for Initial Head & Legacy
-- ============================================================================
alter table public.household_head_transfer_audit
  alter column previous_head_member_id drop not null,
  alter column previous_head_new_relation drop not null;

alter table public.household_head_transfer_audit
  add column if not exists operation_type text not null default 'transfer',
  add column if not exists replaced_legacy_relation text null;

alter table public.household_head_transfer_audit
  drop constraint if exists household_head_transfer_audit_members_distinct,
  drop constraint if exists household_head_transfer_audit_prev_rel_valid,
  drop constraint if exists household_head_transfer_audit_operation_type_valid,
  drop constraint if exists household_head_transfer_audit_operation_shape,
  drop constraint if exists household_head_transfer_audit_legacy_rel_valid;

alter table public.household_head_transfer_audit
  add constraint household_head_transfer_audit_operation_type_valid
    check (operation_type in ('initial_designation', 'legacy_hea_normalization', 'transfer')),
  add constraint household_head_transfer_audit_legacy_rel_valid
    check (
      replaced_legacy_relation is null
      or (
        nullif(pg_catalog.btrim(replaced_legacy_relation), '') is not null
        and pg_catalog.length(pg_catalog.btrim(replaced_legacy_relation)) <= 100
      )
    ),
  add constraint household_head_transfer_audit_operation_shape
    check (
      (
        previous_head_member_id is null
        and previous_head_new_relation is null
        and operation_type in ('initial_designation', 'legacy_hea_normalization')
      )
      or (
        previous_head_member_id is not null
        and previous_head_member_id <> new_head_member_id
        and nullif(pg_catalog.btrim(previous_head_new_relation), '') is not null
        and pg_catalog.length(pg_catalog.btrim(previous_head_new_relation)) <= 80
        and pg_catalog.lower(pg_catalog.btrim(previous_head_new_relation)) <> 'head'
        and operation_type in ('transfer', 'legacy_hea_normalization')
      )
    );

-- ============================================================================
-- 3. Diagnostics in compute_household_completeness(uuid) for Legacy "hea"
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
  v_legacy_hea_count integer := 0;
  v_legacy_hea_id uuid := null;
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
        and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head'
    )::integer,
    count(*) filter (
      where m.relation is not null
        and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'hea'
    )::integer
  into v_actual_count, v_incomplete_members, v_head_member_count, v_legacy_hea_count
  from public.members as m
  where m.house_id = p_house_id;

  v_actual_count := coalesce(v_actual_count, 0);
  v_incomplete_members := coalesce(v_incomplete_members, 0);
  v_head_member_count := coalesce(v_head_member_count, 0);
  v_legacy_hea_count := coalesce(v_legacy_hea_count, 0);
  v_has_head_member := v_head_member_count = 1;

  if v_legacy_hea_count = 1 then
    select m.id
      into v_legacy_hea_id
      from public.members as m
     where m.house_id = p_house_id
       and m.relation is not null
       and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'hea'
     limit 1;
  end if;

  if v_has_head_member then
    select m.id, m.full_name, m.gender
      into v_head_member_id, v_head_member_full_name, v_head_member_gender
      from public.members as m
     where m.house_id = p_house_id
       and m.relation is not null
       and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head'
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
    'legacy_hea_member_count', v_legacy_hea_count,
    'legacy_hea_member_id', case when v_legacy_hea_count = 1 then v_legacy_hea_id else null end,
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
-- 4. Unified Atomic Helper: transfer_household_head_internal(...)
--    Supports:
--      - First-time Head designation in headless households (prior args NULL)
--      - In-place normalization of single legacy 'hea' record to 'Head'
--      - Explicit replacement of single legacy 'hea' record + promotion of other
--      - Standard Head transfer when a canonical Head already exists
-- ============================================================================
create or replace function public.transfer_household_head_internal(
  p_actor_user_id uuid,
  p_actor_role text,
  p_house_id uuid,
  p_previous_head_member_id uuid,
  p_new_head_member_id uuid,
  p_previous_head_new_relation text,
  p_expected_previous_head_row_version bigint,
  p_expected_new_head_row_version bigint,
  p_expected_details_row_version bigint default null,
  p_transfer_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_prev_rel text;
  v_has_prev_id boolean := false;
  v_has_prev_rel boolean := false;
  v_has_prev_ver boolean := false;
  v_reason text;
  v_locks jsonb;
  v_owner_uid text;
  v_house_status text;
  v_is_approved boolean;
  v_head_count integer := 0;
  v_hea_count integer := 0;
  v_old_head public.members%rowtype;
  v_hea_member public.members%rowtype;
  v_has_old_head boolean := false;
  v_operation_type text;
  v_replaced_legacy_rel text := null;
  v_new_head public.members%rowtype;
  v_new_head_name text;
  v_details_count integer := 0;
  v_has_details boolean := false;
  v_details public.house_details%rowtype;
  v_official_ward text;
  v_official_locality text;
  v_details_ward text;
  v_details_locality text;
  v_today date;
  v_computed_age integer;
  v_updated_old_head public.members%rowtype;
  v_updated_new_head public.members%rowtype;
  v_updated_details public.house_details%rowtype;
  v_eval jsonb;
  v_completeness jsonb;
  v_audit_id uuid;
begin
  if p_actor_user_id is null or
     p_actor_role is null or
     p_actor_role not in ('household', 'committee', 'admin') then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null or p_new_head_member_id is null then
    raise exception 'Valid household and member identifiers are required.'
      using errcode = '22023';
  end if;

  v_prev_rel := nullif(pg_catalog.btrim(coalesce(p_previous_head_new_relation, '')), '');
  v_has_prev_id := p_previous_head_member_id is not null;
  v_has_prev_rel := v_prev_rel is not null;
  v_has_prev_ver := p_expected_previous_head_row_version is not null;

  if v_has_prev_id or v_has_prev_rel or v_has_prev_ver then
    if not (v_has_prev_id and v_has_prev_rel and v_has_prev_ver) then
      raise exception 'Previous Household Head ID, new relationship, and row version must all be provided together or omitted together.'
        using errcode = '22023';
    end if;

    if p_previous_head_member_id = p_new_head_member_id then
      raise exception 'The new Household Head must be a different member from the current Household Head.'
        using errcode = '22023';
    end if;

    if pg_catalog.length(v_prev_rel) > 80 then
      raise exception 'Previous Household Head relationship must not exceed 80 characters.'
        using errcode = '22023';
    end if;

    if pg_catalog.lower(v_prev_rel) = 'head' then
      raise exception 'Previous Household Head relationship cannot be Head.'
        using errcode = '22023';
    end if;

    if p_expected_previous_head_row_version < 1 then
      raise exception 'Valid integer expected_previous_head_row_version is required.'
        using errcode = '22023';
    end if;
  end if;

  v_reason := nullif(pg_catalog.btrim(coalesce(p_transfer_reason, '')), '');
  if v_reason is not null and pg_catalog.length(v_reason) > 300 then
    raise exception 'Transfer reason must not exceed 300 characters.'
      using errcode = '22023';
  end if;

  if p_expected_new_head_row_version is null or p_expected_new_head_row_version < 1 then
    raise exception 'Valid integer expected_new_head_row_version is required.'
      using errcode = '22023';
  end if;

  if p_expected_details_row_version is not null and p_expected_details_row_version < 1 then
    raise exception 'expected_details_row_version must be a positive integer when provided.'
      using errcode = '22023';
  end if;

  -- Acquire deterministic global locks in established hierarchy before reading/mutating:
  -- 771903 (owner user) -> 2102 (canonical house) -> houses -> house_details -> members
  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_owner_uid := v_locks ->> 'user_id';
  v_house_status := coalesce(v_locks ->> 'status', '');
  v_is_approved := coalesce((v_locks ->> 'is_approved')::boolean, false);

  if p_actor_role = 'household' then
    if v_owner_uid is null or v_owner_uid <> p_actor_user_id::text then
      raise exception 'Forbidden: caller is not the registered owner of this household.'
        using errcode = '42501';
    end if;
  end if;

  if v_house_status not in ('draft', 'pending', 'approved') then
    raise exception 'Household Head transfer is not allowed in current household status (%).',
      v_house_status
      using errcode = 'P0004';
  end if;

  if (v_house_status = 'approved' and not v_is_approved) or
     (v_house_status in ('draft', 'pending') and v_is_approved) then
    raise exception 'Household status and approval state are inconsistent (% / %). Reconcile household status before transferring Household Head.',
      v_house_status,
      v_is_approved
      using errcode = 'P0004';
  end if;

  select
    count(*) filter (
      where m.relation is not null
        and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head'
    )::integer,
    count(*) filter (
      where m.relation is not null
        and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'hea'
    )::integer
  into v_head_count, v_hea_count
  from public.members as m
  where m.house_id = p_house_id;

  v_head_count := coalesce(v_head_count, 0);
  v_hea_count := coalesce(v_hea_count, 0);

  if v_head_count > 1 then
    raise exception 'Multiple Household Head records exist for this household.'
      using errcode = '23505';
  end if;

  if v_head_count = 1 then
    select m.*
      into v_old_head
      from public.members as m
     where m.house_id = p_house_id
       and m.relation is not null
       and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head'
     limit 1;

    if not found then
      raise exception 'Household Head state changed elsewhere; reload before continuing.'
        using errcode = '40001';
    end if;

    if not v_has_prev_id then
      raise exception 'A Household Head record already exists for this household; specify the current Head new relationship to transfer Household Head.'
        using errcode = '23505';
    end if;

    if v_old_head.id <> p_previous_head_member_id or
       v_old_head.row_version <> p_expected_previous_head_row_version then
      raise exception 'Current Household Head record changed elsewhere; reload before transferring.'
        using errcode = '40001';
    end if;

    v_has_old_head := true;
    v_operation_type := 'transfer';
  else
    -- Zero canonical 'head' records exist: distinguish genuinely headless
    -- vs single/multiple inconsistent legacy 'hea' records safely.
    if v_hea_count > 1 then
      raise exception 'Multiple members have ambiguous incomplete legacy "hea" relationships in this household. Update those members before setting the Household Head.'
        using errcode = 'P0004';
    end if;

    if v_hea_count = 1 then
      select m.*
        into v_hea_member
        from public.members as m
       where m.house_id = p_house_id
         and m.relation is not null
         and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'hea'
       limit 1;

      if not found then
        raise exception 'Household Head state changed elsewhere; reload before continuing.'
          using errcode = '40001';
      end if;

      v_replaced_legacy_rel := v_hea_member.relation;
      v_operation_type := 'legacy_hea_normalization';

      if v_hea_member.id = p_new_head_member_id then
        -- Normalizing the single legacy 'hea' member directly to 'Head'.
        if v_has_prev_id then
          raise exception 'Current Household Head changed elsewhere; reload before continuing.'
            using errcode = '40001';
        end if;
        v_has_old_head := false;
      else
        -- Promoting a different member requires explicit new relation for the 'hea' member
        -- so legacy Head information is never silently overwritten or left ambiguous.
        if not v_has_prev_id then
          raise exception 'Legacy incomplete Head ("hea") record exists for this household. Specify their new family relationship or set that member as Household Head.'
            using errcode = 'P0004';
        end if;

        if v_hea_member.id <> p_previous_head_member_id or
           v_hea_member.row_version <> p_expected_previous_head_row_version then
          raise exception 'Current Household Head record changed elsewhere; reload before transferring.'
            using errcode = '40001';
        end if;

        v_old_head := v_hea_member;
        v_has_old_head := true;
      end if;
    else
      -- Truly headless household: disallow stale client belief that a prior Head existed.
      if v_has_prev_id then
        raise exception 'No current Household Head record exists for this household.'
          using errcode = '40001';
      end if;

      v_has_old_head := false;
      v_operation_type := 'initial_designation';
    end if;
  end if;

  select m.*
    into v_new_head
    from public.members as m
   where m.id = p_new_head_member_id
     and m.house_id = p_house_id
   limit 1;

  if not found then
    raise exception 'Selected successor member was not found in this household.'
      using errcode = 'P0002';
  end if;

  if (v_has_old_head and v_new_head.id = v_old_head.id) or
     (v_new_head.relation is not null and
      pg_catalog.lower(pg_catalog.btrim(v_new_head.relation)) = 'head') then
    raise exception 'The selected member is already the current Household Head.'
      using errcode = '22023';
  end if;

  if v_new_head.row_version <> p_expected_new_head_row_version then
    raise exception 'Selected successor member changed elsewhere; reload before transferring.'
      using errcode = '40001';
  end if;

  v_new_head_name := nullif(pg_catalog.btrim(coalesce(v_new_head.full_name, '')), '');
  if v_new_head_name is null then
    raise exception 'Selected successor member must have a non-empty full name before becoming Household Head.'
      using errcode = 'P0004';
  end if;

  if pg_catalog.length(v_new_head_name) > 150 then
    raise exception 'Selected successor full name must not exceed 150 characters.'
      using errcode = '22023';
  end if;

  if v_new_head.gender is null or v_new_head.gender not in ('Male', 'Female', 'Other') then
    raise exception 'Selected successor member must have a valid gender (Male, Female, or Other) before becoming Household Head.'
      using errcode = 'P0004';
  end if;

  v_today := (pg_catalog.timezone('Asia/Kolkata', pg_catalog.now()))::date;

  if v_has_old_head then
    if v_old_head.date_of_birth is not null then
      if v_old_head.date_of_birth > v_today then
        raise exception 'Current Household Head has a future date of birth. Update the member record before transferring Household Head.'
          using errcode = 'P0004';
      end if;
      v_computed_age := pg_catalog.date_part('year', pg_catalog.age(v_today, v_old_head.date_of_birth))::integer;
      if v_computed_age < 0 or v_computed_age > 130 then
        raise exception 'Current Household Head has an out-of-range date of birth (age 0 to 130). Update the member record before transferring Household Head.'
          using errcode = 'P0004';
      end if;
    elsif v_old_head.age is not null and (v_old_head.age < 0 or v_old_head.age > 130) then
      raise exception 'Current Household Head has an invalid age (must be 0 to 130). Update the member record before transferring Household Head.'
        using errcode = 'P0004';
    end if;
  end if;

  if v_new_head.date_of_birth is not null then
    if v_new_head.date_of_birth > v_today then
      raise exception 'Selected successor member has a future date of birth. Update the member record before transferring Household Head.'
        using errcode = 'P0004';
    end if;
    v_computed_age := pg_catalog.date_part('year', pg_catalog.age(v_today, v_new_head.date_of_birth))::integer;
    if v_computed_age < 0 or v_computed_age > 130 then
      raise exception 'Selected successor member has an out-of-range date of birth (age 0 to 130). Update the member record before transferring Household Head.'
        using errcode = 'P0004';
    end if;
  elsif v_new_head.age is not null and (v_new_head.age < 0 or v_new_head.age > 130) then
    raise exception 'Selected successor member has an invalid age (must be 0 to 130). Update the member record before transferring Household Head.'
      using errcode = 'P0004';
  end if;

  select count(*)::integer
    into v_details_count
    from public.house_details as hd
   where hd.house_id = p_house_id;

  if v_details_count > 1 then
    raise exception 'Exactly one household details record is required'
      using errcode = 'P0004';
  end if;

  v_has_details := v_details_count = 1;
  if v_has_details then
    select hd.*
      into v_details
      from public.house_details as hd
     where hd.house_id = p_house_id
     order by hd.id
     limit 1;

    if p_expected_details_row_version is null then
      raise exception 'Household details changed elsewhere; reload before transferring.'
        using errcode = '40001';
    end if;

    if v_details.row_version <> p_expected_details_row_version then
      raise exception 'Household details changed elsewhere; reload before transferring.'
        using errcode = '40001';
    end if;

    v_official_ward := nullif(pg_catalog.btrim(coalesce(v_locks ->> 'mahall_ward_number', '')), '');
    v_official_locality := nullif(pg_catalog.btrim(coalesce(v_locks ->> 'locality', '')), '');
    v_details_ward := nullif(pg_catalog.btrim(coalesce(v_details.mahall_ward_number, '')), '');
    v_details_locality := nullif(pg_catalog.btrim(coalesce(v_details.locality, '')), '');

    if v_official_ward is not null and
       v_details_ward is not null and
       v_official_ward <> v_details_ward then
      raise exception 'Stored household ward conflicts with the official house assignment. Reconcile with the official house values before transferring Household Head.'
        using errcode = 'P0004';
    end if;

    if v_official_locality is not null and
       v_details_locality is not null and
       v_official_locality <> v_details_locality then
      raise exception 'Stored household locality conflicts with the official house assignment. Reconcile with the official house values before transferring Household Head.'
        using errcode = 'P0004';
    end if;
  else
    if v_house_status <> 'draft' then
      raise exception 'Household details record was not found'
        using errcode = 'P0002';
    end if;

    if p_expected_details_row_version is not null then
      raise exception 'Household details changed elsewhere; reload before transferring.'
        using errcode = '40001';
    end if;
  end if;

  -- Step 1: Demote previous Head (or replaced legacy 'hea' member) FIRST
  -- so idx_members_one_head_per_house stays satisfied without deleting anyone.
  if v_has_old_head then
    update public.members as m
       set relation = v_prev_rel
     where m.id = v_old_head.id
       and m.house_id = p_house_id
       and m.row_version = p_expected_previous_head_row_version
    returning m.* into v_updated_old_head;

    if not found then
      raise exception 'Current Household Head record changed elsewhere; reload before transferring.'
        using errcode = '40001';
    end if;
  end if;

  -- Step 2: Promote selected member to Head without overwriting their personal name
  update public.members as m
     set relation = 'Head'
   where m.id = v_new_head.id
     and m.house_id = p_house_id
     and m.row_version = p_expected_new_head_row_version
  returning m.* into v_updated_new_head;

  if not found then
    raise exception 'Selected successor member changed elsewhere; reload before transferring.'
      using errcode = '40001';
  end if;

  -- Step 3: Synchronize house_details.head_name without modifying expected_member_count
  if not v_has_details then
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
      v_new_head_name
    )
    returning * into v_updated_details;
  elsif v_details.head_name is distinct from v_new_head_name then
    update public.house_details as hd
       set head_name = v_new_head_name
     where hd.id = v_details.id
       and hd.house_id = p_house_id
       and hd.row_version = p_expected_details_row_version
    returning hd.* into v_updated_details;

    if not found then
      raise exception 'Household details changed elsewhere; reload before transferring.'
        using errcode = '40001';
    end if;
  else
    v_updated_details := v_details;
  end if;

  -- Step 4: Evaluate household completeness (and draft -> pending if now complete)
  v_eval := public.evaluate_and_apply_household_completion(p_house_id);
  v_completeness := v_eval -> 'completeness';

  if coalesce((v_completeness ->> 'head_member_count')::integer, 0) <> 1 or
     (v_completeness ->> 'head_member_id') is distinct from v_updated_new_head.id::text or
     (v_completeness ->> 'head_member_valid') is distinct from 'true' or
     (v_completeness ->> 'head_name_matches') is distinct from 'true' then
    raise exception 'Head transfer did not satisfy household completeness invariants'
      using errcode = '23514';
  end if;

  -- Step 5: Record immutable audit log
  insert into public.household_head_transfer_audit (
    house_id,
    previous_head_member_id,
    new_head_member_id,
    previous_head_new_relation,
    operation_type,
    replaced_legacy_relation,
    actor_user_id,
    actor_role,
    transfer_reason
  )
  values (
    p_house_id,
    case when v_has_old_head then v_updated_old_head.id else null end,
    v_updated_new_head.id,
    case when v_has_old_head then v_prev_rel else null end,
    v_operation_type,
    v_replaced_legacy_rel,
    p_actor_user_id,
    p_actor_role,
    v_reason
  )
  returning id into v_audit_id;

  return pg_catalog.jsonb_build_object(
    'success', true,
    'operation_type', v_operation_type,
    'audit_id', v_audit_id,
    'previous_head', case
      when v_has_old_head then pg_catalog.jsonb_build_object(
        'id', v_updated_old_head.id,
        'house_id', v_updated_old_head.house_id,
        'relation', v_updated_old_head.relation,
        'row_version', v_updated_old_head.row_version,
        'updated_at', v_updated_old_head.updated_at
      )
      else null
    end,
    'new_head', pg_catalog.jsonb_build_object(
      'id', v_updated_new_head.id,
      'house_id', v_updated_new_head.house_id,
      'relation', v_updated_new_head.relation,
      'row_version', v_updated_new_head.row_version,
      'updated_at', v_updated_new_head.updated_at
    ),
    'details', pg_catalog.jsonb_build_object(
      'id', v_updated_details.id,
      'head_name', v_updated_details.head_name,
      'expected_member_count', v_updated_details.expected_member_count,
      'row_version', v_updated_details.row_version,
      'updated_at', v_updated_details.updated_at
    ),
    'household', pg_catalog.jsonb_build_object(
      'id', p_house_id,
      'status', coalesce(v_eval ->> 'household_status', v_house_status),
      'is_approved', coalesce((v_eval ->> 'is_approved')::boolean, v_is_approved)
    ),
    'household_status', v_eval ->> 'household_status',
    'previous_status', v_eval ->> 'previous_status',
    'is_approved', coalesce((v_eval ->> 'is_approved')::boolean, v_is_approved),
    'transitioned_to_pending', coalesce((v_eval ->> 'transitioned_to_pending')::boolean, false),
    'completeness', v_completeness
  );
end;
$$;

revoke all on function public.transfer_household_head_internal(
  uuid, text, uuid, uuid, uuid, text, bigint, bigint, bigint, text
) from public, anon, authenticated, service_role;

-- ============================================================================
-- 5. Update Public Wrappers with Optional Previous Head Parameters
-- ============================================================================
create or replace function public.transfer_household_head(
  p_house_id uuid,
  p_previous_head_member_id uuid default null,
  p_new_head_member_id uuid default null,
  p_previous_head_new_relation text default null,
  p_expected_previous_head_row_version bigint default null,
  p_expected_new_head_row_version bigint default null,
  p_expected_details_row_version bigint default null,
  p_transfer_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller_uid uuid := auth.uid();
  v_caller_house_id uuid;
begin
  if v_caller_uid is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null then
    raise exception 'Valid household ID is required.' using errcode = '22023';
  end if;

  select hu.house_id
    into v_caller_house_id
    from public.household_users as hu
   where hu.user_id = v_caller_uid
   limit 1;

  if not found or
     v_caller_house_id is null or
     v_caller_house_id <> p_house_id or
     public.get_authenticated_household_id() is distinct from p_house_id then
    raise exception 'Forbidden: caller is not the registered owner of this household.'
      using errcode = '42501';
  end if;

  return public.transfer_household_head_internal(
    v_caller_uid,
    'household',
    p_house_id,
    p_previous_head_member_id,
    p_new_head_member_id,
    p_previous_head_new_relation,
    p_expected_previous_head_row_version,
    p_expected_new_head_row_version,
    p_expected_details_row_version,
    p_transfer_reason
  );
end;
$$;

revoke all on function public.transfer_household_head(
  uuid, uuid, uuid, text, bigint, bigint, bigint, text
) from public, anon, service_role;

grant execute on function public.transfer_household_head(
  uuid, uuid, uuid, text, bigint, bigint, bigint, text
) to authenticated;

create or replace function public.staff_transfer_household_head(
  p_staff_user_id uuid,
  p_house_id uuid,
  p_previous_head_member_id uuid default null,
  p_new_head_member_id uuid default null,
  p_previous_head_new_relation text default null,
  p_expected_previous_head_row_version bigint default null,
  p_expected_new_head_row_version bigint default null,
  p_expected_details_row_version bigint default null,
  p_transfer_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff record;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

  if not found or
     coalesce(v_staff.is_active, false) is false or
     v_staff.role is null or
     v_staff.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  return public.transfer_household_head_internal(
    p_staff_user_id,
    v_staff.role,
    p_house_id,
    p_previous_head_member_id,
    p_new_head_member_id,
    p_previous_head_new_relation,
    p_expected_previous_head_row_version,
    p_expected_new_head_row_version,
    p_expected_details_row_version,
    p_transfer_reason
  );
end;
$$;

revoke all on function public.staff_transfer_household_head(
  uuid, uuid, uuid, uuid, text, bigint, bigint, bigint, text
) from public, anon, authenticated;

grant execute on function public.staff_transfer_household_head(
  uuid, uuid, uuid, uuid, text, bigint, bigint, bigint, text
) to service_role;

-- ============================================================================
-- 6. Extend autosave_member:
--    - Keep ALL ordinary-UPDATE Head conversion protections intact (so UPDATE
--      cannot bypass transfer_household_head or silently overwrite legacy 'hea').
--    - Allow INSERTing a newly added member as Head when NO canonical 'head'
--      and NO legacy 'hea' record exists across draft, pending, AND approved.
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
  v_existing_hea_id uuid := null;
  v_hd_id uuid := null;
  v_hd_head_name text := null;
  v_hd_ward text := null;
  v_hd_locality text := null;
  v_official_ward text := null;
  v_official_locality text := null;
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
    if v_relation is not null and pg_catalog.lower(v_relation) = 'head' then
      v_relation := 'Head';
    end if;
  end if;

  v_will_be_head :=
    v_relation is not null
    and pg_catalog.lower(pg_catalog.btrim(v_relation)) = 'head';

  -- Enforce Head immutability, uniqueness, and transfer workflow integrity
  if p_is_update then
    if v_was_head and not v_will_be_head then
      raise exception 'Household Head designation cannot be removed or reassigned here.'
        using errcode = 'P0004';
    end if;
    if not v_was_head and v_will_be_head then
      if not v_is_draft then
        raise exception 'Existing member relationship cannot be changed to Head directly. Use Set as Household Head.'
          using errcode = 'P0004';
      end if;
      if nullif(pg_catalog.btrim(coalesce(v_existing.relation, '')), '') is not null then
        raise exception 'Existing family member relationship (%) cannot be converted directly. Use Set as Household Head.',
          v_existing.relation
          using errcode = 'P0004';
      end if;
      if v_existing_head_id is not null and v_existing_head_id <> p_member_id then
        raise exception 'A Household Head record already exists for this household.'
          using errcode = '23505';
      end if;
      if v_existing_hea_id is not null and v_existing_hea_id <> p_member_id then
        raise exception 'Legacy incomplete Head ("hea") record exists for this household. Specify their new family relationship or set that member as Household Head.'
          using errcode = 'P0004';
      end if;
    end if;
  else
    -- Inserting a brand-new member as Household Head is allowed across
    -- draft, pending, AND approved ONLY when no Head and no legacy 'hea' exists.
    if v_will_be_head then
      if v_existing_head_id is not null then
        raise exception 'A Household Head record already exists for this household.'
          using errcode = '23505';
      end if;
      if v_existing_hea_id is not null then
        raise exception 'Legacy incomplete Head ("hea") record exists for this household. Designate or resolve that member before adding another Household Head.'
          using errcode = 'P0004';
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
      if v_official_ward is not null and
         nullif(pg_catalog.btrim(coalesce(v_hd_ward, '')), '') is not null and
         v_official_ward <> nullif(pg_catalog.btrim(coalesce(v_hd_ward, '')), '') then
        raise exception 'Stored household ward conflicts with the official house assignment.'
          using errcode = 'P0004';
      end if;
      if v_official_locality is not null and
         nullif(pg_catalog.btrim(coalesce(v_hd_locality, '')), '') is not null and
         v_official_locality <> nullif(pg_catalog.btrim(coalesce(v_hd_locality, '')), '') then
        raise exception 'Stored household locality conflicts with the official house assignment.'
          using errcode = 'P0004';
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
-- 7. Ownership Alignment & Post-Migration Assertions
-- ============================================================================
do $ownership_and_postconditions$
declare
  v_owner_oid oid;
  v_owner_name text;
  v_fn_name text;
  v_proc record;
  v_hash text;
  v_bad_keyword_calls bigint;
begin
  v_owner_oid := pg_catalog.current_setting('mahall_first_head.pre_owner_oid')::oid;
  v_owner_name := pg_catalog.pg_get_userbyid(v_owner_oid);

  if v_owner_name is null then
    raise exception 'Could not determine established RPC owner name';
  end if;

  execute pg_catalog.format(
    'alter function public.compute_household_completeness(uuid) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.transfer_household_head_internal(uuid, text, uuid, uuid, uuid, text, bigint, bigint, bigint, text) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.transfer_household_head(uuid, uuid, uuid, text, bigint, bigint, bigint, text) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.staff_transfer_household_head(uuid, uuid, uuid, uuid, text, bigint, bigint, bigint, text) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.autosave_member(uuid, uuid, boolean, bigint, jsonb) owner to %I',
    v_owner_name
  );

  if (select count(*) from public.houses) <> pg_catalog.current_setting('mahall_first_head.pre_houses_count')::bigint or
     (select count(*) from public.house_details) <> pg_catalog.current_setting('mahall_first_head.pre_details_count')::bigint or
     (select count(*) from public.members) <> pg_catalog.current_setting('mahall_first_head.pre_members_count')::bigint or
     (select count(*) filter (where expected_member_count is not null) from public.house_details) <>
       pg_catalog.current_setting('mahall_first_head.pre_non_null_expected')::bigint then
    raise exception 'Postcondition failed: existing household data or expected_member_count changed unexpectedly';
  end if;

  foreach v_fn_name in array array[
    'public.compute_household_completeness(uuid)',
    'public.transfer_household_head_internal(uuid, text, uuid, uuid, uuid, text, bigint, bigint, bigint, text)'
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

  foreach v_fn_name in array array[
    'public.transfer_household_head(uuid, uuid, uuid, text, bigint, bigint, bigint, text)',
    'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)'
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
       not has_function_privilege('authenticated', v_fn_name, 'EXECUTE') or
       has_function_privilege('public', v_fn_name, 'EXECUTE') or
       has_function_privilege('anon', v_fn_name, 'EXECUTE') or
       has_function_privilege('service_role', v_fn_name, 'EXECUTE') then
      raise exception 'Postcondition failed: resident RPC % grants or configuration invalid', v_fn_name;
    end if;
  end loop;

  v_fn_name := 'public.staff_transfer_household_head(uuid, uuid, uuid, uuid, text, bigint, bigint, bigint, text)';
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
    raise exception 'Postcondition failed: staff transfer RPC grants or configuration invalid';
  end if;

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.delete_member_safely(uuid, uuid, bigint)');
  if v_hash is distinct from pg_catalog.current_setting('mahall_first_head.delete_member_hash') then
    raise exception 'Postcondition failed: delete_member_safely was modified unexpectedly';
  end if;

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)');
  if v_hash is distinct from pg_catalog.current_setting('mahall_first_head.staff_designate_hash') then
    raise exception 'Postcondition failed: staff_designate_approved_existing_head was modified unexpectedly';
  end if;

  select pg_catalog.md5(pg_catalog.pg_get_indexdef(i.indexrelid))
    into v_hash
    from pg_catalog.pg_index as i
   where i.indexrelid = pg_catalog.to_regclass('public.idx_members_one_head_per_house');
  if v_hash is distinct from pg_catalog.current_setting('mahall_first_head.head_index_hash') then
    raise exception 'Postcondition failed: idx_members_one_head_per_house was modified unexpectedly';
  end if;

  select count(*)
    into v_bad_keyword_calls
    from pg_catalog.pg_proc as p
    join pg_catalog.pg_namespace as n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.prosrc ~* '\ypg_catalog\s*\.\s*(greatest|least|position)\s*\(';
  if v_bad_keyword_calls > 0 then
    raise exception 'Postcondition failed: invalid pg_catalog-qualified SQL keyword expression detected';
  end if;
end;
$ownership_and_postconditions$;

commit;
