-- Migration: 20261105220000_household_draft_lifecycle.sql
-- Description: Establishes draft lifecycle status, atomic submission RPC (submit_household_for_approval),
--              updates claim_household_for_user to initialize households in 'draft' status,
--              updates get_my_authorized_modules to permit draft households to access their dashboard,
--              and updates release_household_claim to purge household registration operations.

begin;

-- ============================================================================
-- 1. Update public.houses status check constraint to support 'draft'
-- ============================================================================
alter table public.houses
  drop constraint if exists houses_status_check;

alter table public.houses
  add constraint houses_status_check
  check (status in ('unclaimed', 'draft', 'pending', 'approved', 'rejected', 'archived'));

-- ============================================================================
-- 2. Update get_my_authorized_modules() to authorize 'household' module for draft
-- ============================================================================
create or replace function public.get_my_authorized_modules()
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_modules text[] := array[]::text[];
  v_staff_role text;
  v_staff_active boolean;
  v_has_household boolean;
begin
  if v_uid is null then
    return v_modules;
  end if;

  -- 1. Resolve staff role from public.committee_members (active staff only)
  select cm.role, cm.is_active
    into v_staff_role, v_staff_active
    from public.committee_members as cm
   where cm.user_id = v_uid
   limit 1;

  if v_staff_role is not null and v_staff_active = true then
    if v_staff_role = 'admin' then
      v_modules := array_append(v_modules, 'admin');
    elsif v_staff_role = 'committee' then
      v_modules := array_append(v_modules, 'committee');
    end if;
  end if;

  -- 2. Resolve household membership from public.household_users join public.houses
  -- Mapped households in draft, pending, approved, or rejected state retain household access
  select exists (
    select 1
      from public.household_users as hu
      join public.houses as h
        on h.id = hu.house_id
     where hu.user_id = v_uid
       and h.status in ('draft', 'pending', 'approved', 'rejected')
  ) into v_has_household;

  if v_has_household then
    v_modules := array_append(v_modules, 'household');
  end if;

  return v_modules;
end;
$$;

revoke all on function public.get_my_authorized_modules() from public, anon;
grant execute on function public.get_my_authorized_modules() to authenticated, service_role;

-- ============================================================================
-- 3. Update claim_household_for_user() to set initial status = 'draft'
-- ============================================================================
create or replace function public.claim_household_for_user(
  p_operation_uuid uuid,
  p_auth_user_id uuid,
  p_phone_number text,
  p_mahall_house_number text,
  p_house_name text,
  p_head_name text,
  p_contact_phone text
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
  v_clean_contact_phone text;
  v_house_name text;
  v_head_name text;
begin
  -- 1. Validate inputs
  if p_operation_uuid is null or p_auth_user_id is null or p_phone_number is null or
     p_mahall_house_number is null or p_house_name is null or p_head_name is null or
     p_contact_phone is null then
    raise exception 'Missing required parameters for claim_household_for_user';
  end if;

  v_clean_phone := trim(p_phone_number);
  if v_clean_phone !~ '^[6-9][0-9]{9}$' then
    raise exception 'Invalid phone number format';
  end if;

  v_clean_contact_phone := trim(p_contact_phone);
  if v_clean_contact_phone !~ '^[6-9][0-9]{9}$' then
    raise exception 'Invalid contact phone format';
  end if;

  v_house_name := trim(p_house_name);
  if length(v_house_name) = 0 then
    raise exception 'House name cannot be empty';
  end if;

  v_head_name := trim(p_head_name);
  if length(v_head_name) = 0 then
    raise exception 'Head of family name cannot be empty';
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

  if v_op.auth_user_id <> p_auth_user_id or v_op.phone_number <> v_clean_phone or v_op.mahall_house_number <> p_mahall_house_number then
    raise exception 'Registration operation parameters do not match operation record';
  end if;

  -- 3. Lock and verify the target house row
  select id, mahall_house_number, status, phone_number, is_committee_managed, mahall_ward_number, locality
    into v_house
    from public.houses
   where mahall_house_number = p_mahall_house_number
     for update;

  if not found then
    raise exception 'Official house not found for Mahall house number: %', p_mahall_house_number;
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

  -- 4. Verify no household mapping or pre-existing resident data exists for this house or user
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

  -- 5. Enforce global phone uniqueness across identities and houses
  if exists (select 1 from public.user_phone_identities where phone_number = v_clean_phone and user_id <> p_auth_user_id) then
    raise exception 'Mobile number is already registered to another account';
  end if;

  if exists (select 1 from public.houses where phone_number = v_clean_phone and id <> v_house.id) then
    raise exception 'Mobile number is already associated with another house';
  end if;

  -- 6. Insert or update user_phone_identities
  insert into public.user_phone_identities (user_id, phone_number, updated_at)
  values (p_auth_user_id, v_clean_phone, now())
  on conflict (user_id) do update
    set phone_number = excluded.phone_number,
        updated_at = now();

  -- 7. Update public.houses to initial DRAFT state (not pending!)
  update public.houses
     set phone_number = v_clean_phone,
         status = 'draft',
         is_approved = false,
         is_committee_managed = false,
         claimed_at = now()
   where id = v_house.id;

  -- 8. Insert household_users mapping
  insert into public.household_users (user_id, house_id)
  values (p_auth_user_id, v_house.id);

  -- 9. Insert initial clean house_details row with real collected values
  insert into public.house_details (
    house_id,
    mahall_house_number,
    house_name,
    head_name,
    phone_number,
    mahall_ward_number,
    locality
  )
  values (
    v_house.id,
    v_house.mahall_house_number,
    v_house_name,
    v_head_name,
    v_clean_contact_phone,
    v_house.mahall_ward_number,
    v_house.locality
  );

  -- 10. Update operation status to completed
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

revoke all on function public.claim_household_for_user(uuid, uuid, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.claim_household_for_user(uuid, uuid, text, text, text, text, text) to service_role;

-- ============================================================================
-- 4. Atomic Function: submit_household_for_approval(uuid)
--    Enforces server-side validation of household & family info before transitioning
--    status from 'draft' or 'rejected' to 'pending'.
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

  -- Lock target house row and verify status
  select id, status, is_approved, mahall_house_number
    into v_house
    from public.houses
   where id = p_house_id
     for update;

  if not found then
    raise exception 'Household not found: %', p_house_id;
  end if;

  if v_house.status not in ('draft', 'rejected') then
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

  if trim(coalesce(v_details.head_name, '')) = '' or
     trim(coalesce(v_details.house_name, '')) = '' or
     trim(coalesce(v_details.phone_number, '')) = '' then
    raise exception 'Head of family name, house name, and phone number are required';
  end if;

  -- Validate family members: at least 1 member record required
  select count(*)
    into v_member_count
    from public.members
   where house_id = p_house_id;

  if v_member_count = 0 then
    raise exception 'At least one family member record is required before submission';
  end if;

  -- Transition status to pending
  update public.houses
     set status = 'pending',
         is_approved = false,
         updated_at = now()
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
-- 5. Update release_household_claim() to clean up registration operations
-- ============================================================================
create or replace function public.release_household_claim(
  p_target_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_house record;
  v_user_id uuid;
  v_is_staff boolean := false;
begin
  if p_target_house_id is null then
    raise exception 'Missing target_house_id';
  end if;

  -- 1. Lock the house row
  select id, mahall_house_number, status, phone_number, is_committee_managed, mahall_ward_number, locality
    into v_house
    from public.houses
   where id = p_target_house_id
     for update;

  if not found then
    raise exception 'Target house not found: %', p_target_house_id;
  end if;

  -- 2. Retrieve mapped Auth UUID if one exists
  select user_id
    into v_user_id
    from public.household_users
   where house_id = p_target_house_id;

  -- 3. Check if this user identity also has an active staff role
  if v_user_id is not null then
    select exists (
      select 1
        from public.committee_members
       where user_id = v_user_id
    ) into v_is_staff;
  end if;

  -- 4. Remove household application data (approvals, members, details, mapping, registration operations)
  delete from public.approvals where house_id = p_target_house_id;
  delete from public.members where house_id = p_target_house_id;
  delete from public.house_details where house_id = p_target_house_id;
  delete from public.household_users where house_id = p_target_house_id;
  delete from public.household_registration_operations where house_id = p_target_house_id;

  -- 5. If this is a household-only user (not staff), remove phone identity mapping
  --    and record pending cleanup for Auth reconciliation
  if v_user_id is not null and not v_is_staff then
    delete from public.user_phone_identities where user_id = v_user_id;

    insert into public.pending_auth_cleanups (
      auth_user_id,
      house_id,
      reason,
      status
    )
    values (
      v_user_id,
      p_target_house_id,
      'household_removal',
      'pending'
    );
  end if;

  -- 6. Reset public.houses to unclaimed official record
  -- Preserves mahall_house_number, mahall_ward_number, and locality!
  update public.houses
     set status = 'unclaimed',
         is_approved = false,
         is_committee_managed = false,
         phone_number = null,
         claimed_at = null
   where id = p_target_house_id;

  return jsonb_build_object(
    'success', true,
    'house_id', p_target_house_id,
    'mahall_house_number', v_house.mahall_house_number,
    'auth_user_id', v_user_id,
    'is_staff', v_is_staff,
    'should_delete_auth_user', (v_user_id is not null and not v_is_staff)
  );
end;
$$;

revoke all on function public.release_household_claim(uuid) from public, anon, authenticated;
grant execute on function public.release_household_claim(uuid) to service_role;

-- ============================================================================
-- 6. Prevent direct client status updates on public.houses
--    Revoke UPDATE privilege on public.houses from authenticated users.
--    Drop houses_owner_update_status policy so no direct client UPDATE is permitted.
--    Status transitions from draft/rejected to pending are strictly governed by the
--    server-side submit_household_for_approval(uuid) SECURITY DEFINER RPC.
-- ============================================================================
drop policy if exists "houses_owner_update_status" on public.houses;

revoke update on table public.houses from authenticated;
revoke update (status, is_approved) on table public.houses from authenticated;

-- ============================================================================
-- 7. Verification Assertions
-- ============================================================================
do $$
declare
  v_col text;
begin
  -- Assertion 1: houses_status_check exists
  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.houses'::regclass
       and conname = 'houses_status_check'
  ) then
    raise exception 'Security assertion failed: houses_status_check does not exist';
  end if;

  -- Assertion 2: submit_household_for_approval exists and has execute privilege for authenticated
  if not has_function_privilege('authenticated', 'public.submit_household_for_approval(uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.submit_household_for_approval(uuid)', 'EXECUTE') then
    raise exception 'Security assertion failed: submit_household_for_approval permissions incorrect';
  end if;

  -- Assertion 3: authenticated cannot directly update public.houses
  if has_table_privilege('authenticated', 'public.houses', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'status', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'is_approved', 'UPDATE') then
    raise exception 'Security assertion failed: authenticated still has UPDATE privileges on public.houses';
  end if;

  -- Assertion 4: houses_owner_update_status policy does not exist on public.houses
  if exists (
    select 1
      from pg_catalog.pg_policy
     where polrelid = 'public.houses'::regclass
       and polname = 'houses_owner_update_status'
  ) then
    raise exception 'Security assertion failed: houses_owner_update_status policy still exists on public.houses';
  end if;

  -- Assertion 5: authenticated retains required SELECT on houses, house_details, and members
  if not has_column_privilege('authenticated', 'public.houses', 'status', 'SELECT') or
     not has_column_privilege('authenticated', 'public.houses', 'mahall_house_number', 'SELECT') or
     not has_table_privilege('authenticated', 'public.house_details', 'SELECT') or
     not has_table_privilege('authenticated', 'public.members', 'SELECT') then
    raise exception 'Security assertion failed: authenticated lost required read privileges';
  end if;

  -- Assertion 6: authenticated retains required column-level INSERT/UPDATE on house_details & members, plus DELETE on members
  if not has_table_privilege('authenticated', 'public.members', 'DELETE') then
    raise exception 'Security assertion failed: authenticated lacks required DELETE on public.members';
  end if;

  foreach v_col in array array[
    'house_id', 'mahall_house_number', 'head_name', 'father_name', 'father_alive',
    'house_name', 'mahall_ward_number', 'locality', 'phone_number', 'whatsapp_number',
    'ration_card_no', 'house_type', 'ration_card_type'
  ] loop
    if not has_column_privilege('authenticated', 'public.house_details', v_col, 'INSERT') or
       not has_column_privilege('authenticated', 'public.house_details', v_col, 'UPDATE') then
      raise exception 'Security assertion failed: authenticated lacks required column privilege on public.house_details(%)', v_col;
    end if;
  end loop;

  foreach v_col in array array[
    'house_id', 'full_name', 'gender', 'age', 'relation', 'marital_status',
    'education', 'occupation', 'madrasa_education', 'disease', 'handicapped', 'remarks'
  ] loop
    if not has_column_privilege('authenticated', 'public.members', v_col, 'INSERT') or
       not has_column_privilege('authenticated', 'public.members', v_col, 'UPDATE') then
      raise exception 'Security assertion failed: authenticated lacks required column privilege on public.members(%)', v_col;
    end if;
  end loop;
end;
$$;

commit;
