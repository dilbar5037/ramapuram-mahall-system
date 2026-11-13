-- ============================================================================
-- Migration: 20261108203000_simplified_household_registration.sql
-- Description: Supports simplified public household registration by making the
--              three deferred household details (p_house_name, p_head_name,
--              p_contact_phone) optional with DEFAULT NULL in
--              public.claim_household_for_user.
--
--              Removes mandatory null/empty validation for those three parameters
--              and eliminates the initial insert into public.house_details,
--              allowing residents to complete household details post-login.
--
--              Preserves 7-parameter signature identity, transaction locks,
--              auto-provisioning, draft status, user mappings, audit operation
--              completion, SECURITY DEFINER, empty search_path, and service_role
--              execution privilege.
-- ============================================================================

-- 1. Update claim_household_for_user() with DEFAULT NULL for the 3 deferred parameters
create or replace function public.claim_household_for_user(
  p_operation_uuid uuid,
  p_auth_user_id uuid,
  p_phone_number text,
  p_mahall_house_number text,
  p_house_name text default null,
  p_head_name text default null,
  p_contact_phone text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_op record;
  v_house record;
  v_clean_phone text;
  v_clean_house_number text;
  v_house_lock bigint;
begin
  -- 1. Validate mandatory registration inputs
  if p_operation_uuid is null or p_auth_user_id is null or p_phone_number is null or
     p_mahall_house_number is null then
    raise exception 'Missing required parameters for claim_household_for_user';
  end if;

  v_clean_phone := trim(p_phone_number);
  if v_clean_phone !~ '^[6-9][0-9]{9}$' then
    raise exception 'Invalid phone number format';
  end if;

  -- Canonical normalization: trim and uppercase
  v_clean_house_number := upper(trim(p_mahall_house_number));
  if length(v_clean_house_number) = 0 then
    raise exception 'Mahall house number cannot be empty';
  end if;

  -- 2. Lock and verify the registration operation row
  select *
    into v_op
    from public.household_registration_operations
   where operation_uuid = p_operation_uuid
     for update;

  if not found then
    raise exception 'Registration operation not found: %', p_operation_uuid;
  end if;

  if v_op.status <> 'auth_created' then
    raise exception 'Registration operation invalid state: expected auth_created, got %', v_op.status;
  end if;

  if v_op.auth_user_id <> p_auth_user_id or v_op.phone_number <> v_clean_phone or upper(trim(v_op.mahall_house_number)) <> v_clean_house_number then
    raise exception 'Registration operation parameters do not match operation record';
  end if;

  -- 3. Acquire transaction-level advisory lock on canonical house number
  --    Namespace 2102 for normalized official Mahall house identity to prevent race conditions
  v_house_lock := (2102::bigint << 32) | (pg_catalog.hashtext('house:' || v_clean_house_number)::bigint & 4294967295::bigint);
  perform pg_catalog.pg_advisory_xact_lock(v_house_lock);

  -- 4. Auto-provision official house record if not already present
  --    Uses ON CONFLICT on the canonical unique expression index
  insert into public.houses (
    mahall_house_number,
    status,
    is_approved,
    is_committee_managed,
    created_at
  )
  values (
    v_clean_house_number,
    'unclaimed',
    false,
    false,
    now()
  )
  on conflict ((upper(trim(mahall_house_number)))) do nothing;

  -- 5. Lock and verify the target house row using canonical expression lookup
  select id, mahall_house_number, status, phone_number, is_committee_managed, mahall_ward_number, locality
    into v_house
    from public.houses
   where upper(trim(mahall_house_number)) = v_clean_house_number
     for update;

  if not found then
    raise exception 'Official house not found for Mahall house number: %', v_clean_house_number;
  end if;

  if v_house.status <> 'unclaimed' then
    raise exception 'House is not in unclaimed state';
  end if;

  if v_house.is_committee_managed = true then
    raise exception 'House is committee-managed and cannot be claimed online';
  end if;

  if v_house.phone_number is not null then
    raise exception 'House already has an associated phone number';
  end if;

  -- 6. Verify no household mapping or pre-existing resident data exists for this house or user
  if exists (select 1 from public.household_users where house_id = v_house.id) then
    raise exception 'House is already mapped to a user';
  end if;

  if exists (select 1 from public.household_users where user_id = p_auth_user_id) then
    raise exception 'User is already mapped to a house';
  end if;

  if exists (select 1 from public.house_details where house_id = v_house.id) then
    raise exception 'House already contains household details';
  end if;

  if exists (select 1 from public.members where house_id = v_house.id) then
    raise exception 'House already contains member records';
  end if;

  if exists (select 1 from public.approvals where house_id = v_house.id) then
    raise exception 'House already contains approval records';
  end if;

  -- 7. Enforce global phone uniqueness across identities and houses
  if exists (select 1 from public.user_phone_identities where phone_number = v_clean_phone and user_id <> p_auth_user_id) then
    raise exception 'Mobile number is already registered to another account';
  end if;

  if exists (select 1 from public.houses where phone_number = v_clean_phone and id <> v_house.id) then
    raise exception 'Mobile number is already associated with another house';
  end if;

  -- 8. Insert or update user_phone_identities
  insert into public.user_phone_identities (user_id, phone_number, updated_at)
  values (p_auth_user_id, v_clean_phone, now())
  on conflict (user_id) do update
    set phone_number = excluded.phone_number,
        updated_at = now();

  -- 9. Update public.houses to initial DRAFT state (not pending!)
  --    Note: mahall_house_number, mahall_ward_number, and locality are preserved!
  update public.houses
     set phone_number = v_clean_phone,
         status = 'draft',
         is_approved = false,
         is_committee_managed = false,
         claimed_at = now()
   where id = v_house.id;

  -- 10. Insert household_users mapping
  insert into public.household_users (user_id, house_id)
  values (p_auth_user_id, v_house.id);

  -- (Note: Household details creation is deferred until the resident completes the form post-login)

  -- 11. Update operation status to completed
  update public.household_registration_operations
     set status = 'completed',
         house_id = v_house.id,
         updated_at = now()
   where operation_uuid = p_operation_uuid;

  return jsonb_build_object(
    'success', true,
    'house_id', v_house.id,
    'mahall_house_number', v_house.mahall_house_number,
    'status', 'draft'
  );
end;
$$;

-- 2. Revoke and Grant Permissions (Service-role only)
revoke all on function public.claim_household_for_user(uuid, uuid, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.claim_household_for_user(uuid, uuid, text, text, text, text, text) to service_role;

-- ============================================================================
-- 3. Verification Assertions
-- ============================================================================
do $$
begin
  -- Assertion 1: Original seven-argument function identity still exists
  if not exists (
    select 1
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'claim_household_for_user'
       and p.pronargs = 7
  ) then
    raise exception 'Assertion 1 failed: public.claim_household_for_user with 7 arguments does not exist';
  end if;

  -- Assertion 2: Exactly three trailing parameters have defaults
  if not exists (
    select 1
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'claim_household_for_user'
       and p.pronargs = 7
       and p.pronargdefaults = 3
  ) then
    raise exception 'Assertion 2 failed: claim_household_for_user does not have exactly 3 default arguments';
  end if;

  -- Assertion 3: Function remains SECURITY DEFINER
  if not exists (
    select 1
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'claim_household_for_user'
       and p.prosecdef = true
  ) then
    raise exception 'Assertion 3 failed: claim_household_for_user is not SECURITY DEFINER';
  end if;

  -- Assertion 4: search_path remains empty
  if not exists (
    select 1
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'claim_household_for_user'
       and exists (
         select 1
           from pg_catalog.unnest(p.proconfig) as cfg
          where cfg = 'search_path=' or cfg = 'search_path=""' or cfg ~ '^search_path=\s*"?\s*"?$'
       )
  ) then
    raise exception 'Assertion 4 failed: claim_household_for_user does not have an empty search_path';
  end if;

  -- Assertion 5 & 6: Permissions check (service_role can execute; anon and authenticated cannot)
  if not has_function_privilege('service_role', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') then
    raise exception 'Assertion 5/6 failed: claim_household_for_user permissions incorrect';
  end if;

  -- Assertion 7: Function body no longer inserts into public.house_details
  if exists (
    select 1
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'claim_household_for_user'
       and p.prosrc ~* 'insert\s+into\s+(public\.)?house_details'
  ) then
    raise exception 'Assertion 7 failed: claim_household_for_user still contains insert into house_details';
  end if;

  -- Assertion 8: Staff self-household claim function remains present and unchanged
  if not exists (
    select 1
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'claim_household_for_authenticated_user'
       and p.pronargs = 7
       and p.prosecdef = true
  ) or
  not has_function_privilege('authenticated', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
  has_function_privilege('anon', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
  has_function_privilege('service_role', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') then
    raise exception 'Assertion 8 failed: claim_household_for_authenticated_user was modified or is invalid';
  end if;
end;
$$;
