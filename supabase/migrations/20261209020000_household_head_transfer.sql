-- ============================================================================
-- Migration: 20261209020000_household_head_transfer.sql
-- Description: Adds atomic, concurrency-safe Household Head transfer across
--              draft, pending, and approved households for both verified
--              household owners and active Admin / Committee staff.
--
-- Design & Guarantees:
-- 1. Creates immutable public.household_head_transfer_audit (RLS enabled,
--    no client/service_role direct table grants, no duplicated name snapshots).
-- 2. Adds private helper public.transfer_household_head_internal(...) executing
--    in one transaction under acquire_household_mutation_locks(p_house_id).
-- 3. Adds public.transfer_household_head(...) executable only by authenticated
--    and strictly verified via auth.uid() + public.household_users ownership.
-- 4. Adds public.staff_transfer_household_head(...) executable only by
--    service_role (called by manage-committee-members after JWT + staff checks).
-- 5. Demotes the previous Head to an explicit non-Head relationship FIRST,
--    then promotes the selected existing member to Head, syncs
--    house_details.head_name, never deletes the previous Head, never overwrites
--    personal names, never modifies expected_member_count (preserving NULLs),
--    and preserves idx_members_one_head_per_house and autosave_member guards.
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
  v_non_null_expected bigint;
  v_autosave_owner oid;
  v_staff_owner oid;
  v_hash text;
  v_fn_name text;
  v_proc record;
begin
  if pg_catalog.to_regclass('public.houses') is null or
     pg_catalog.to_regclass('public.house_details') is null or
     pg_catalog.to_regclass('public.members') is null or
     pg_catalog.to_regclass('public.household_users') is null or
     pg_catalog.to_regclass('public.committee_members') is null then
    raise exception 'Preflight failed: required core household or staff table is missing';
  end if;

  if pg_catalog.to_regclass('public.household_head_transfer_audit') is not null or
     pg_catalog.to_regprocedure(
       'public.transfer_household_head_internal(uuid, text, uuid, uuid, uuid, text, bigint, bigint, bigint, text)'
     ) is not null or
     pg_catalog.to_regprocedure(
       'public.transfer_household_head(uuid, uuid, uuid, text, bigint, bigint, bigint, text)'
     ) is not null or
     pg_catalog.to_regprocedure(
       'public.staff_transfer_household_head(uuid, uuid, uuid, uuid, text, bigint, bigint, bigint, text)'
     ) is not null then
    raise exception 'Preflight failed: Household Head transfer table or function already exists';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.houses'::regclass
       and attname in ('id', 'status', 'is_approved', 'mahall_house_number', 'mahall_ward_number', 'locality')
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 6
  ) or not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.house_details'::regclass
       and attname in ('id', 'house_id', 'head_name', 'expected_member_count', 'row_version', 'updated_at')
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 6
  ) or not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.members'::regclass
       and attname in ('id', 'house_id', 'full_name', 'gender', 'relation', 'row_version', 'updated_at')
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 7
  ) or not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.household_users'::regclass
       and attname in ('user_id', 'house_id')
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 2
  ) or not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.committee_members'::regclass
       and attname in ('user_id', 'role', 'is_active')
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 3
  ) then
    raise exception 'Preflight failed: required household, member, or staff columns are missing';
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
    'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)',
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
    into v_autosave_owner
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.autosave_member(uuid, uuid, boolean, bigint, jsonb)');

  select p.proowner
    into v_staff_owner
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)');

  if v_autosave_owner is null or v_staff_owner is null or v_autosave_owner <> v_staff_owner then
    raise exception 'Preflight failed: established RPC ownership is missing or inconsistent';
  end if;

  select count(*) into v_houses_count from public.houses;
  select count(*) into v_details_count from public.house_details;
  select count(*) into v_members_count from public.members;
  select count(*) filter (where expected_member_count is not null)
    into v_non_null_expected
    from public.house_details;

  perform pg_catalog.set_config('mahall_head_transfer.pre_houses_count', v_houses_count::text, true);
  perform pg_catalog.set_config('mahall_head_transfer.pre_details_count', v_details_count::text, true);
  perform pg_catalog.set_config('mahall_head_transfer.pre_members_count', v_members_count::text, true);
  perform pg_catalog.set_config('mahall_head_transfer.pre_non_null_expected', v_non_null_expected::text, true);
  perform pg_catalog.set_config('mahall_head_transfer.pre_owner_oid', v_staff_owner::text, true);

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.autosave_member(uuid, uuid, boolean, bigint, jsonb)');
  perform pg_catalog.set_config('mahall_head_transfer.autosave_member_hash', v_hash, true);

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.delete_member_safely(uuid, uuid, bigint)');
  perform pg_catalog.set_config('mahall_head_transfer.delete_member_hash', v_hash, true);

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)');
  perform pg_catalog.set_config('mahall_head_transfer.staff_designate_hash', v_hash, true);

  select pg_catalog.md5(pg_catalog.pg_get_indexdef(i.indexrelid))
    into v_hash
    from pg_catalog.pg_index as i
   where i.indexrelid = pg_catalog.to_regclass('public.idx_members_one_head_per_house');
  perform pg_catalog.set_config('mahall_head_transfer.head_index_hash', v_hash, true);
end;
$preconditions$;

-- ============================================================================
-- 2. Immutable Audit Table: public.household_head_transfer_audit
-- ============================================================================
create table public.household_head_transfer_audit (
  id uuid primary key default pg_catalog.gen_random_uuid(),
  house_id uuid not null,
  previous_head_member_id uuid not null,
  new_head_member_id uuid not null,
  previous_head_new_relation text not null,
  actor_user_id uuid not null,
  actor_role text not null,
  transfer_reason text null,
  created_at timestamptz not null default pg_catalog.now(),
  constraint household_head_transfer_audit_members_distinct
    check (previous_head_member_id <> new_head_member_id),
  constraint household_head_transfer_audit_prev_rel_valid
    check (
      nullif(pg_catalog.btrim(previous_head_new_relation), '') is not null
      and pg_catalog.length(pg_catalog.btrim(previous_head_new_relation)) <= 80
      and pg_catalog.lower(pg_catalog.btrim(previous_head_new_relation)) <> 'head'
    ),
  constraint household_head_transfer_audit_actor_role_valid
    check (actor_role in ('household', 'committee', 'admin')),
  constraint household_head_transfer_audit_reason_valid
    check (
      transfer_reason is null
      or (
        pg_catalog.length(pg_catalog.btrim(transfer_reason)) > 0
        and pg_catalog.length(pg_catalog.btrim(transfer_reason)) <= 300
      )
    )
);

create index idx_household_head_transfer_audit_house_created
  on public.household_head_transfer_audit (house_id, created_at desc);

alter table public.household_head_transfer_audit
  enable row level security;

revoke all on table public.household_head_transfer_audit
  from public, anon, authenticated, service_role;

-- ============================================================================
-- 3. Internal Atomic Helper: transfer_household_head_internal(...)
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
  v_reason text;
  v_locks jsonb;
  v_owner_uid text;
  v_house_status text;
  v_is_approved boolean;
  v_head_count integer := 0;
  v_old_head public.members%rowtype;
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

  if p_house_id is null or
     p_previous_head_member_id is null or
     p_new_head_member_id is null then
    raise exception 'Valid household and member identifiers are required.'
      using errcode = '22023';
  end if;

  if p_previous_head_member_id = p_new_head_member_id then
    raise exception 'The new Household Head must be a different member from the current Household Head.'
      using errcode = '22023';
  end if;

  v_prev_rel := nullif(pg_catalog.btrim(coalesce(p_previous_head_new_relation, '')), '');
  if v_prev_rel is null then
    raise exception 'A new family relationship is required for the previous Household Head.'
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

  v_reason := nullif(pg_catalog.btrim(coalesce(p_transfer_reason, '')), '');
  if v_reason is not null and pg_catalog.length(v_reason) > 300 then
    raise exception 'Transfer reason must not exceed 300 characters.'
      using errcode = '22023';
  end if;

  if p_expected_previous_head_row_version is null or p_expected_previous_head_row_version < 1 then
    raise exception 'Valid integer expected_previous_head_row_version is required.'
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

  select count(*)::integer
    into v_head_count
    from public.members as m
   where m.house_id = p_house_id
     and m.relation is not null
     and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head';

  if v_head_count = 0 then
    raise exception 'No current Household Head record exists for this household.'
      using errcode = 'P0004';
  end if;

  if v_head_count > 1 then
    raise exception 'Multiple Household Head records exist for this household.'
      using errcode = '23505';
  end if;

  select m.*
    into v_old_head
    from public.members as m
   where m.house_id = p_house_id
     and m.relation is not null
     and pg_catalog.lower(pg_catalog.btrim(m.relation)) = 'head'
   limit 1;

  if not found then
    raise exception 'No current Household Head record exists for this household.'
      using errcode = 'P0004';
  end if;

  if v_old_head.id <> p_previous_head_member_id then
    raise exception 'The current Household Head changed elsewhere; reload before transferring.'
      using errcode = '40001';
  end if;

  if v_old_head.row_version <> p_expected_previous_head_row_version then
    raise exception 'Current Household Head record changed elsewhere; reload before transferring.'
      using errcode = '40001';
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

  if v_new_head.id = v_old_head.id or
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

  -- Validate existing age / date_of_birth for both members up front so
  -- trg_sync_member_age_from_dob cannot abort mid-transfer with an untyped error.
  v_today := (pg_catalog.timezone('Asia/Kolkata', pg_catalog.now()))::date;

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

  -- Step 1: Demote previous Head first so idx_members_one_head_per_house stays satisfied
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

  -- Step 4: Evaluate household completeness (and draft->pending if now complete)
  v_eval := public.evaluate_and_apply_household_completion(p_house_id);
  v_completeness := v_eval -> 'completeness';

  if coalesce((v_completeness ->> 'head_member_count')::integer, 0) <> 1 or
     (v_completeness ->> 'head_member_id') is distinct from v_updated_new_head.id::text or
     (v_completeness ->> 'head_member_valid') is distinct from 'true' or
     (v_completeness ->> 'head_name_matches') is distinct from 'true' then
    raise exception 'Head transfer did not satisfy household completeness invariants'
      using errcode = '23514';
  end if;

  -- Step 5: Record immutable transfer audit log without duplicate name snapshots
  insert into public.household_head_transfer_audit (
    house_id,
    previous_head_member_id,
    new_head_member_id,
    previous_head_new_relation,
    actor_user_id,
    actor_role,
    transfer_reason
  )
  values (
    p_house_id,
    v_updated_old_head.id,
    v_updated_new_head.id,
    v_prev_rel,
    p_actor_user_id,
    p_actor_role,
    v_reason
  )
  returning id into v_audit_id;

  return pg_catalog.jsonb_build_object(
    'success', true,
    'audit_id', v_audit_id,
    'previous_head', pg_catalog.jsonb_build_object(
      'id', v_updated_old_head.id,
      'house_id', v_updated_old_head.house_id,
      'relation', v_updated_old_head.relation,
      'row_version', v_updated_old_head.row_version,
      'updated_at', v_updated_old_head.updated_at
    ),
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
-- 4. Resident Owner RPC: public.transfer_household_head(...)
-- ============================================================================
create or replace function public.transfer_household_head(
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
  v_caller_uid uuid := auth.uid();
  v_caller_house_id uuid;
begin
  if v_caller_uid is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null then
    raise exception 'Valid household ID is required.' using errcode = '22023';
  end if;

  -- Fast pre-lock ownership check before acquiring locks on any household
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

-- ============================================================================
-- 5. Staff RPC: public.staff_transfer_household_head(...)
-- ============================================================================
create or replace function public.staff_transfer_household_head(
  p_staff_user_id uuid,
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
  v_staff record;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  -- Lock the acting staff member's committee_members row FOR SHARE before
  -- acquiring any household mutation locks inside transfer_household_head_internal.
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
-- 6. Ownership Alignment
-- ============================================================================
do $ownership$
declare
  v_owner_name text;
begin
  select pg_catalog.pg_get_userbyid(p.proowner)
    into v_owner_name
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)'
   );

  if v_owner_name is null then
    raise exception 'Could not determine established RPC owner';
  end if;

  execute pg_catalog.format(
    'alter table public.household_head_transfer_audit owner to %I',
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
end;
$ownership$;

-- ============================================================================
-- 7. Post-Migration Assertions
-- ============================================================================
do $postconditions$
declare
  v_fn_name text;
  v_proc record;
  v_owner_oid oid;
  v_audit_owner oid;
  v_hash text;
  v_bad_keyword_calls bigint;
begin
  -- Verify zero household or member row-count / expected_member_count side effects
  if (select count(*) from public.houses) <> pg_catalog.current_setting('mahall_head_transfer.pre_houses_count')::bigint or
     (select count(*) from public.house_details) <> pg_catalog.current_setting('mahall_head_transfer.pre_details_count')::bigint or
     (select count(*) from public.members) <> pg_catalog.current_setting('mahall_head_transfer.pre_members_count')::bigint or
     (select count(*) filter (where expected_member_count is not null) from public.house_details) <>
       pg_catalog.current_setting('mahall_head_transfer.pre_non_null_expected')::bigint then
    raise exception 'Postcondition failed: existing household data changed during migration';
  end if;

  -- Verify audit table RLS, ownership, and zero direct client/service privileges
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.household_head_transfer_audit'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Postcondition failed: RLS disabled on public.household_head_transfer_audit';
  end if;

  v_owner_oid := pg_catalog.current_setting('mahall_head_transfer.pre_owner_oid')::oid;
  select c.relowner
    into v_audit_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.household_head_transfer_audit'::regclass;

  if v_audit_owner is distinct from v_owner_oid then
    raise exception 'Postcondition failed: audit table owner mismatch';
  end if;

  if has_table_privilege('public', 'public.household_head_transfer_audit', 'SELECT') or
     has_table_privilege('public', 'public.household_head_transfer_audit', 'INSERT') or
     has_table_privilege('anon', 'public.household_head_transfer_audit', 'SELECT') or
     has_table_privilege('anon', 'public.household_head_transfer_audit', 'INSERT') or
     has_table_privilege('authenticated', 'public.household_head_transfer_audit', 'SELECT') or
     has_table_privilege('authenticated', 'public.household_head_transfer_audit', 'INSERT') or
     has_table_privilege('service_role', 'public.household_head_transfer_audit', 'SELECT') or
     has_table_privilege('service_role', 'public.household_head_transfer_audit', 'INSERT') then
    raise exception 'Postcondition failed: direct table grants must be revoked on household_head_transfer_audit';
  end if;

  -- Verify internal helper is SECURITY DEFINER, empty search_path, unprivileged
  v_fn_name := 'public.transfer_household_head_internal(uuid, text, uuid, uuid, uuid, text, bigint, bigint, bigint, text)';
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
    raise exception 'Postcondition failed: internal transfer helper security configuration invalid';
  end if;

  -- Verify resident transfer RPC strictly executable by authenticated only
  v_fn_name := 'public.transfer_household_head(uuid, uuid, uuid, text, bigint, bigint, bigint, text)';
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
    raise exception 'Postcondition failed: resident transfer RPC grants or configuration invalid';
  end if;

  -- Verify staff transfer RPC strictly executable by service_role only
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

  -- Verify untouched existing Head/delete/designation functions & unique index
  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.autosave_member(uuid, uuid, boolean, bigint, jsonb)');
  if v_hash is distinct from pg_catalog.current_setting('mahall_head_transfer.autosave_member_hash') then
    raise exception 'Postcondition failed: autosave_member was modified unexpectedly';
  end if;

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.delete_member_safely(uuid, uuid, bigint)');
  if v_hash is distinct from pg_catalog.current_setting('mahall_head_transfer.delete_member_hash') then
    raise exception 'Postcondition failed: delete_member_safely was modified unexpectedly';
  end if;

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)');
  if v_hash is distinct from pg_catalog.current_setting('mahall_head_transfer.staff_designate_hash') then
    raise exception 'Postcondition failed: staff_designate_approved_existing_head was modified unexpectedly';
  end if;

  select pg_catalog.md5(pg_catalog.pg_get_indexdef(i.indexrelid))
    into v_hash
    from pg_catalog.pg_index as i
   where i.indexrelid = pg_catalog.to_regclass('public.idx_members_one_head_per_house');
  if v_hash is distinct from pg_catalog.current_setting('mahall_head_transfer.head_index_hash') then
    raise exception 'Postcondition failed: idx_members_one_head_per_house was modified unexpectedly';
  end if;

  -- Confirm zero pg_catalog.greatest/least/position traps in public functions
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
$postconditions$;

commit;
