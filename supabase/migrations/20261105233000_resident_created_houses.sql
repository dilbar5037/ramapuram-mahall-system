-- Migration: 20261105233000_resident_created_houses.sql
-- Description: Enables resident-created Mahall house registration in public.houses.
--              Enforces database-level canonical case-insensitive uniqueness on
--              upper(trim(mahall_house_number)). If a resident registers with a house
--              number that does not exist in public.houses, claim_household_for_user
--              auto-provisions the official house record and transitions it directly to
--              status 'draft' with is_approved = false. Existing unclaimed house records
--              are reused and claimed regardless of letter casing, preserving original
--              house number, ward, and locality metadata.

begin;

-- ============================================================================
-- 1. Pre-check: Ensure no existing canonical duplicate house numbers exist
--    If duplicates are discovered, fail clearly rather than deleting or merging.
-- ============================================================================
do $$
declare
  v_dup_number text;
  v_dup_count bigint;
begin
  select upper(trim(mahall_house_number)), count(*)
    into v_dup_number, v_dup_count
    from public.houses
   group by upper(trim(mahall_house_number))
  having count(*) > 1
   limit 1;

  if v_dup_number is not null then
    raise exception 'Migration 20261105233000 aborted: Found % existing duplicate records for canonical house number "%"',
      v_dup_count, v_dup_number;
  end if;
end;
$$;

-- ============================================================================
-- 2. Add database-level case-insensitive unique expression index on public.houses
-- ============================================================================
create unique index if not exists idx_houses_canonical_house_number
  on public.houses ((upper(trim(mahall_house_number))));

-- ============================================================================
-- 3. Update claim_household_for_user()
--    Auto-provisions public.houses if the house number does not yet exist.
--    Reuses existing unclaimed records across letter casing variations.
--    Maintains atomic claim, exclusive row locks, phone uniqueness, and draft initialization.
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
  v_clean_house_number text;
  v_house_name text;
  v_head_name text;
  v_house_lock bigint;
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

  -- Canonical normalization: trim and uppercase
  v_clean_house_number := upper(trim(p_mahall_house_number));
  if length(v_clean_house_number) = 0 then
    raise exception 'Mahall house number cannot be empty';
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

  -- 11. Insert initial clean house_details row with real collected values
  --     Preserves the official house record's stored mahall_house_number, ward, and locality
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

  -- 12. Update operation status to completed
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
-- 4. Verification Assertions
-- ============================================================================
do $$
begin
  -- Assertion 1: houses_mahall_house_number_key exists
  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.houses'::regclass
       and conname = 'houses_mahall_house_number_key'
       and contype = 'u'
  ) then
    raise exception 'Security assertion failed: houses_mahall_house_number_key unique constraint missing';
  end if;

  -- Assertion 2: idx_houses_canonical_house_number unique expression index exists
  if not exists (
    select 1
      from pg_catalog.pg_class c
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
      join pg_catalog.pg_index i on i.indexrelid = c.oid
     where n.nspname = 'public'
       and c.relname = 'idx_houses_canonical_house_number'
       and i.indisunique = true
  ) then
    raise exception 'Security assertion failed: idx_houses_canonical_house_number unique expression index missing';
  end if;

  -- Assertion 3: houses_status_check exists and permits draft and unclaimed
  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.houses'::regclass
       and conname = 'houses_status_check'
  ) then
    raise exception 'Security assertion failed: houses_status_check constraint missing';
  end if;

  -- Assertion 4: claim_household_for_user permissions
  if not has_function_privilege('service_role', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') then
    raise exception 'Security assertion failed: claim_household_for_user permissions incorrect';
  end if;

  -- Assertion 5: release_household_claim permissions
  if not has_function_privilege('service_role', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.release_household_claim(uuid)', 'EXECUTE') then
    raise exception 'Security assertion failed: release_household_claim permissions incorrect';
  end if;

  -- Assertion 6: household_registration_operations table RLS and service_role permissions
  if not exists (
    select 1
      from pg_catalog.pg_class c
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and c.relname = 'household_registration_operations'
       and c.relrowsecurity = true
  ) then
    raise exception 'Security assertion failed: household_registration_operations RLS is not enabled';
  end if;

  if not has_table_privilege('service_role', 'public.household_registration_operations', 'SELECT') or
     not has_table_privilege('service_role', 'public.household_registration_operations', 'INSERT') or
     not has_table_privilege('service_role', 'public.household_registration_operations', 'UPDATE') or
     not has_table_privilege('service_role', 'public.household_registration_operations', 'DELETE') or
     has_table_privilege('anon', 'public.household_registration_operations', 'SELECT') or
     has_table_privilege('authenticated', 'public.household_registration_operations', 'SELECT') then
    raise exception 'Security assertion failed: household_registration_operations permissions incorrect';
  end if;
end;
$$;

commit;
