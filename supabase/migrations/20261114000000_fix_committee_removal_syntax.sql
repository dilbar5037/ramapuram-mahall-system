-- ============================================================================
-- Migration: 20261114000000_fix_committee_removal_syntax.sql
-- Description: Correct SQL syntactic construct qualification in permanent
--              Committee removal and auth cleanup claiming functions.
--
-- Fixes PostgreSQL runtime error SQLSTATE 42883 (undefined_function) caused by
-- qualifying the built-in SQL keywords/constructs COALESCE and GREATEST with
-- pg_catalog. in functions that specify SET search_path = ''.
-- ============================================================================

-- ============================================================================
-- 1. Atomic Cleanup-Job Claiming Function with Lease Expiry Recovery (Corrected)
-- ============================================================================
create or replace function public.claim_committee_auth_cleanup(
  p_committee_member_id uuid,
  p_lease_seconds integer default 60
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
  v_lease_seconds integer;
begin
  if p_committee_member_id is null then
    raise exception 'Missing required committee_member_id'
      using errcode = 'P0001';
  end if;

  v_lease_seconds := greatest(coalesce(p_lease_seconds, 60), 10);

  -- 1. Try to find and lock an unfinished committee_removal job
  -- Recovers stale processing jobs if lease has expired
  select id, auth_user_id, status, attempts, last_attempt_at
    into v_job
    from public.pending_auth_cleanups
   where committee_member_id = p_committee_member_id
     and reason = 'committee_removal'
     and (
       status in ('pending', 'failed')
       or (
         status = 'processing'
         and last_attempt_at < (pg_catalog.now() - (v_lease_seconds || ' seconds')::interval)
       )
     )
   order by created_at desc
   limit 1
   for update skip locked;

  if not found then
    -- Check if it is already completed
    if exists (
      select 1
        from public.pending_auth_cleanups
       where committee_member_id = p_committee_member_id
         and reason = 'committee_removal'
         and status = 'completed'
    ) then
      return pg_catalog.jsonb_build_object(
        'claimed', false,
        'already_completed', true,
        'message', 'Auth cleanup already completed'
      );
    end if;

    -- Either no job exists or another worker actively holds a valid lease
    return pg_catalog.jsonb_build_object(
      'claimed', false,
      'already_completed', false,
      'message', 'No claimable cleanup job found (either none exists or actively processing)'
    );
  end if;

  -- 2. Atomically claim the job by transitioning status to 'processing'
  update public.pending_auth_cleanups
     set status = 'processing',
         attempts = v_job.attempts + 1,
         last_attempt_at = pg_catalog.now(),
         updated_at = pg_catalog.now()
   where id = v_job.id;

  return pg_catalog.jsonb_build_object(
    'claimed', true,
    'already_completed', false,
    'job_id', v_job.id,
    'auth_user_id', v_job.auth_user_id,
    'attempts', v_job.attempts + 1
  );
end;
$$;

revoke all on function public.claim_committee_auth_cleanup(uuid, integer)
  from public, anon, authenticated;
grant execute on function public.claim_committee_auth_cleanup(uuid, integer)
  to service_role;

-- ============================================================================
-- 2. Safe Permanent Committee Member Removal RPC (Corrected)
-- ============================================================================
create or replace function public.remove_committee_member_safely(
  p_caller_id uuid,
  p_target_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller record;
  v_target record;
  v_has_household boolean := false;
  v_affected_approvals integer := 0;
begin
  -- 1. Validate mandatory inputs
  if p_caller_id is null or p_target_id is null then
    raise exception 'Missing required caller or target identifier'
      using errcode = 'P0001';
  end if;

  -- 2. Acquire transaction advisory lock (consistent namespace 771902)
  perform pg_catalog.pg_advisory_xact_lock(771902, 1);

  -- 3. Verify authenticated caller permissions
  select id, role
    into v_caller
    from public.committee_members
   where id = p_caller_id
     for share;

  if not found then
    raise exception 'Caller committee account not found'
      using errcode = 'P0002';
  end if;

  if v_caller.role not in ('admin', 'committee') then
    raise exception 'Caller is not authorized to remove committee accounts'
      using errcode = '42501';
  end if;

  -- 4. Self-removal protection
  if p_caller_id = p_target_id then
    raise exception 'Self-removal is not permitted. Another administrator or committee member must remove this account.'
      using errcode = 'P0003';
  end if;

  -- 5. Lock and verify target account (no dependency on is_active)
  select id, user_id, role, name
    into v_target
    from public.committee_members
   where id = p_target_id
     for update;

  if not found then
    raise exception 'Target committee account not found'
      using errcode = 'P0004';
  end if;

  -- 6. Admin protection
  if v_target.role = 'admin' then
    raise exception 'Admin accounts cannot be removed'
      using errcode = 'P0005';
  end if;

  -- 7. Phone-sync pending-operation safety assertion
  if exists (
    select 1
      from public.committee_member_phone_sync_operations
     where member_id = p_target_id::text
  ) then
    raise exception 'Cannot remove committee member with pending phone synchronization operation'
      using errcode = 'P0006';
  end if;

  -- 8. Detect shared household identity
  select exists (
    select 1
      from public.household_users
     where user_id = v_target.user_id
  ) into v_has_household;

  -- 9. Snapshot historical approvals attribution and decouple foreign key
  update public.approvals a
     set approver_name = coalesce(a.approver_name, v_target.name),
         approver_role = coalesce(a.approver_role, v_target.role),
         approved_by = null
   where a.approved_by = v_target.id;
  get diagnostics v_affected_approvals = row_count;

  -- 10. Delete committee member record
  delete from public.committee_members
   where id = p_target_id;

  -- 11. Atomic pending Auth cleanup insertion for Committee-only accounts
  -- Note: user_phone_identities is NOT deleted here; it cascades upon Auth deletion
  if not v_has_household then
    insert into public.pending_auth_cleanups (
      auth_user_id,
      committee_member_id,
      reason,
      status
    ) values (
      v_target.user_id,
      p_target_id,
      'committee_removal',
      'pending'
    );
  end if;

  -- 12. Return minimal operational metadata (no sensitive personal data)
  return pg_catalog.jsonb_build_object(
    'target_id', v_target.id,
    'target_user_id', v_target.user_id,
    'has_household_account', v_has_household,
    'should_delete_auth_user', not v_has_household,
    'affected_approvals', v_affected_approvals
  );
end;
$$;

revoke all on function public.remove_committee_member_safely(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.remove_committee_member_safely(uuid, uuid)
  to service_role;

-- ============================================================================
-- 3. Verification Assertions
-- ============================================================================
do $$
begin
  -- Assertion 1: remove_committee_member_safely exists and has correct permissions
  if not has_function_privilege('service_role', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') then
    raise exception 'Assertion 1 failed: permissions on public.remove_committee_member_safely incorrect';
  end if;

  -- Assertion 2: claim_committee_auth_cleanup exists and has correct permissions
  if not has_function_privilege('service_role', 'public.claim_committee_auth_cleanup(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_committee_auth_cleanup(uuid, integer)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_committee_auth_cleanup(uuid, integer)', 'EXECUTE') then
    raise exception 'Assertion 2 failed: permissions on public.claim_committee_auth_cleanup incorrect';
  end if;
end $$;
