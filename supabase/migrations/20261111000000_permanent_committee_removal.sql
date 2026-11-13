-- ============================================================================
-- Migration: 20261111000000_permanent_committee_removal.sql
-- Description: Backward-Compatible Preparation Migration for Permanent
--              Committee Removal.
--
-- This migration establishes the database primitives required for permanent
-- Committee member removal without breaking the currently deployed Edge Function
-- or Flutter application.
--
-- RETAINED / INSTALLED IN THIS PREPARATION STAGE:
-- 1. pending_auth_cleanups: adds committee_member_id (no FK), extends reason
--    with 'committee_removal', extends status with 'processing', adds unique
--    partial index for unfinished cleanup jobs.
-- 2. claim_committee_auth_cleanup: atomic cleanup-job claiming with lease
--    expiry and crash recovery.
-- 3. approvals: adds nullable approver_name and approver_role; updates
--    approvals_approved_by_fkey to ON DELETE SET NULL.
-- 4. remove_committee_member_safely: atomic permanent removal RPC with
--    caller verification, admin protection, self-removal protection,
--    phone-sync pending-operation safety, shared household protection,
--    approval snapshotting, and atomic pending auth cleanup queuing.
--
-- PRESERVED FOR FULL BACKWARD COMPATIBILITY:
-- - public.committee_members.is_active is PRESERVED (NOT dropped).
-- - public.deactivate_committee_member_safely(text) is PRESERVED (NOT dropped).
-- - public.get_my_authorized_modules() is PRESERVED (NOT modified).
-- - public.claim_household_for_authenticated_user(...) is PRESERVED (NOT modified).
-- - public.set_committee_member_role_safely(...) is PRESERVED (NOT modified).
-- ============================================================================

-- ============================================================================
-- 1. Inactive Account Diagnostic Notice (Preparation Stage)
-- ============================================================================
do $$
declare
  v_inactive_committee_only integer;
  v_inactive_shared integer;
  v_total_inactive integer;
begin
  select count(*)
    into v_inactive_committee_only
    from public.committee_members cm
   where cm.is_active = false
     and not exists (
       select 1 from public.household_users hu where hu.user_id = cm.user_id
     );

  select count(*)
    into v_inactive_shared
    from public.committee_members cm
   where cm.is_active = false
     and exists (
       select 1 from public.household_users hu where hu.user_id = cm.user_id
     );

  v_total_inactive := v_inactive_committee_only + v_inactive_shared;

  if v_total_inactive > 0 then
    raise notice
      'PREPARATION NOTICE: % legacy inactive committee account(s) currently exist (% committee-only, % shared-household). These accounts remain preserved in public.committee_members.is_active and must be reconciled using the new removal workflow prior to the future final cleanup migration.',
      v_total_inactive,
      v_inactive_committee_only,
      v_inactive_shared;
  else
    raise notice
      'PREPARATION NOTICE: 0 legacy inactive committee accounts detected.';
  end if;
end $$;

-- ============================================================================
-- 2. Schema Alterations on public.pending_auth_cleanups
-- ============================================================================
-- Add committee_member_id intentionally with NO foreign key constraint to committee_members
alter table public.pending_auth_cleanups
  add column if not exists committee_member_id uuid;

-- Extend reason check constraint with 'committee_removal'
alter table public.pending_auth_cleanups
  drop constraint if exists pending_auth_cleanups_reason_check;

alter table public.pending_auth_cleanups
  add constraint pending_auth_cleanups_reason_check
  check (reason in ('household_removal', 'house_archived', 'claim_compensation', 'committee_removal'));

-- Extend status check constraint with 'processing'
alter table public.pending_auth_cleanups
  drop constraint if exists pending_auth_cleanups_status_check;

alter table public.pending_auth_cleanups
  add constraint pending_auth_cleanups_status_check
  check (status in ('pending', 'processing', 'failed', 'completed'));

-- General index for committee member cleanup queries
create index if not exists idx_pending_auth_cleanups_committee
  on public.pending_auth_cleanups (committee_member_id, status);

-- Unique partial index enforcing at most one unfinished committee-removal job per committee member
create unique index if not exists idx_pending_auth_cleanups_unique_committee_pending
  on public.pending_auth_cleanups (committee_member_id)
  where reason = 'committee_removal' and status in ('pending', 'processing', 'failed');

-- ============================================================================
-- 3. Atomic Cleanup-Job Claiming Function with Lease Expiry Recovery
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

  v_lease_seconds := pg_catalog.greatest(pg_catalog.coalesce(p_lease_seconds, 60), 10);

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

revoke all on function public.claim_committee_auth_cleanup(uuid, integer) from public, anon, authenticated;
grant execute on function public.claim_committee_auth_cleanup(uuid, integer) to service_role;

-- ============================================================================
-- 4. Historical Approval Preservation on public.approvals
-- ============================================================================
alter table public.approvals
  add column if not exists approver_name text,
  add column if not exists approver_role text;

alter table public.approvals
  drop constraint if exists approvals_approved_by_fkey,
  add constraint approvals_approved_by_fkey
    foreign key (approved_by)
    references public.committee_members (id)
    on delete set null;

-- ============================================================================
-- 5. Safe Permanent Committee Member Removal RPC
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
     set approver_name = pg_catalog.coalesce(a.approver_name, v_target.name),
         approver_role = pg_catalog.coalesce(a.approver_role, v_target.role),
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
-- 6. Verification Assertions (Preparation Stage)
-- ============================================================================
do $$
begin
  -- Assertion 1: is_active column REMAINS on committee_members during preparation
  if not exists (
    select 1
      from pg_catalog.pg_attribute a
      join pg_catalog.pg_class c on c.oid = a.attrelid
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and c.relname = 'committee_members'
       and a.attname = 'is_active'
       and not a.attisdropped
  ) then
    raise exception 'Assertion 1 failed: column is_active must be preserved during preparation';
  end if;

  -- Assertion 2: approvals has approver_name and approver_role columns
  if not exists (
    select 1
      from pg_catalog.pg_attribute a
      join pg_catalog.pg_class c on c.oid = a.attrelid
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and c.relname = 'approvals'
       and a.attname in ('approver_name', 'approver_role')
       and not a.attisdropped
     group by c.oid
    having count(*) = 2
  ) then
    raise exception 'Assertion 2 failed: approver_name or approver_role column missing on public.approvals';
  end if;

  -- Assertion 3: pending_auth_cleanups has committee_member_id column
  if not exists (
    select 1
      from pg_catalog.pg_attribute a
      join pg_catalog.pg_class c on c.oid = a.attrelid
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and c.relname = 'pending_auth_cleanups'
       and a.attname = 'committee_member_id'
       and not a.attisdropped
  ) then
    raise exception 'Assertion 3 failed: committee_member_id missing on public.pending_auth_cleanups';
  end if;

  -- Assertion 4: remove_committee_member_safely exists and has correct permissions
  if not has_function_privilege('service_role', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') then
    raise exception 'Assertion 4 failed: permissions on public.remove_committee_member_safely incorrect';
  end if;

  -- Assertion 5: claim_committee_auth_cleanup exists and has correct permissions
  if not has_function_privilege('service_role', 'public.claim_committee_auth_cleanup(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_committee_auth_cleanup(uuid, integer)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_committee_auth_cleanup(uuid, integer)', 'EXECUTE') then
    raise exception 'Assertion 5 failed: permissions on public.claim_committee_auth_cleanup incorrect';
  end if;

  -- Assertion 6: deactivate_committee_member_safely remains intact during preparation
  if not exists (
    select 1
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'deactivate_committee_member_safely'
  ) then
    raise exception 'Assertion 6 failed: deactivate_committee_member_safely must be preserved during preparation';
  end if;

  -- Assertion 7: set_committee_member_role_safely permissions intact
  if not has_function_privilege('service_role', 'public.set_committee_member_role_safely(text, text)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.set_committee_member_role_safely(text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.set_committee_member_role_safely(text, text)', 'EXECUTE') then
    raise exception 'Assertion 7 failed: permissions on public.set_committee_member_role_safely incorrect';
  end if;

  -- Assertion 8: get_my_authorized_modules permissions intact
  if not has_function_privilege('authenticated', 'public.get_my_authorized_modules()', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.get_my_authorized_modules()', 'EXECUTE') or
     has_function_privilege('anon', 'public.get_my_authorized_modules()', 'EXECUTE') then
    raise exception 'Assertion 8 failed: permissions on public.get_my_authorized_modules incorrect';
  end if;

  -- Assertion 9: claim_household_for_authenticated_user permissions intact
  if not has_function_privilege('authenticated', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('service_role', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') then
    raise exception 'Assertion 9 failed: permissions on public.claim_household_for_authenticated_user incorrect';
  end if;

  -- Assertion 10: service_role does NOT have broad DELETE on committee_members
  if has_table_privilege('service_role', 'public.committee_members', 'DELETE') then
    raise exception 'Assertion 10 failed: service_role has excessive DELETE privilege on public.committee_members';
  end if;
end $$;

-- ============================================================================
-- 7. FUTURE FINAL CLEANUP MIGRATION REQUIREMENTS (DOCUMENTATION ONLY)
-- ============================================================================
-- IMPORTANT: A separate final cleanup migration must be authored and applied
-- strictly AFTER all of the following conditions are met:
--
-- 1. The new Edge Function (manage-committee-members) has been deployed and verified:
--    - Deactivate and Reactivate actions are completely removed.
--    - Queries no longer select or reference committee_members.is_active.
--    - The 'remove' action calls remove_committee_member_safely.
--    - The 'retry_auth_cleanup' action calls claim_committee_auth_cleanup.
--
-- 2. The updated Flutter application (staff_committee_accounts_page.dart) has
--    been deployed and verified:
--    - Deactivate and Reactivate buttons are completely removed.
--    - The Remove Account button calls the new 'remove' action.
--    - Any pending cleanup jobs are displayed with single-click retry.
--
-- 3. Production inactive-account state has been explicitly reconciled:
--    - Any legacy inactive committee members (is_active = false) have been
--      either permanently removed via the new removal workflow or audited.
--
-- WHEN THOSE PRECONDITIONS ARE SATISFIED, the future final migration will:
-- a) Run the fail-closed assertion:
--      do $$
--      declare v_inactive integer;
--      begin
--        select count(*) into v_inactive from public.committee_members where is_active = false;
--        if v_inactive > 0 then
--          raise exception 'Precondition failed: % inactive accounts remain. Reconcile before dropping is_active.', v_inactive
--            using errcode = '23514';
--        end if;
--      end $$;
-- b) Replace public.get_my_authorized_modules() (removing is_active check).
-- c) Replace public.claim_household_for_authenticated_user(...) (removing is_active check).
-- d) Replace public.set_committee_member_role_safely(...) (removing is_active check).
-- e) Drop public.deactivate_committee_member_safely(text).
-- f) Drop column public.committee_members.is_active.
-- ============================================================================
