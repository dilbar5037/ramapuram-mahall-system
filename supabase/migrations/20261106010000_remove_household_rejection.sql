-- Migration: 20261106010000_remove_household_rejection.sql
-- Description: Removes household rejection workflow. Updates submit_household_for_approval()
--              to strictly require initial status 'draft' and eliminates resubmission from
--              rejected status. Only Draft -> Pending -> Approved/Removed lifecycle is permitted.

begin;

-- ============================================================================
-- 1. Update submit_household_for_approval(uuid)
--    Enforces that only households in 'draft' status can be submitted for approval.
--    Eliminates rejected-status resubmissions.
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

  -- Lock target house row and verify status: ONLY draft status can be submitted
  select id, status, is_approved, mahall_house_number
    into v_house
    from public.houses
   where id = p_house_id
     for update;

  if not found then
    raise exception 'Household not found: %', p_house_id;
  end if;

  if v_house.status <> 'draft' then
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
-- 2. Verification Assertions
-- ============================================================================
do $$
begin
  -- Assertion 1: submit_household_for_approval exists and has execute privilege for authenticated
  if not has_function_privilege('authenticated', 'public.submit_household_for_approval(uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.submit_household_for_approval(uuid)', 'EXECUTE') then
    raise exception 'Security assertion failed: submit_household_for_approval permissions incorrect';
  end if;

  -- Assertion 2: claim_household_for_user permissions intact
  if not has_function_privilege('service_role', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') then
    raise exception 'Security assertion failed: claim_household_for_user permissions incorrect';
  end if;

  -- Assertion 3: release_household_claim permissions intact
  if not has_function_privilege('service_role', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.release_household_claim(uuid)', 'EXECUTE') then
    raise exception 'Security assertion failed: release_household_claim permissions incorrect';
  end if;
end;
$$;

commit;
