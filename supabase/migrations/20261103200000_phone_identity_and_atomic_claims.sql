-- Migration: 20261103200000_phone_identity_and_atomic_claims.sql
-- Description: Establishes global phone identity management (public.user_phone_identities),
--              registration operation audit/compensation tracking
--              (public.household_registration_operations), and atomic database operations
--              (claim_household_for_user, release_household_claim, archive_house_safely).

begin;

-- ============================================================================
-- 1. Create public.user_phone_identities
-- ============================================================================
create table if not exists public.user_phone_identities (
  user_id uuid primary key references auth.users (id) on delete cascade,
  phone_number text not null unique,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint check_normalized_indian_mobile
    check (phone_number ~ '^[6-9][0-9]{9}$')
);

-- Enable RLS immediately
alter table public.user_phone_identities enable row level security;

-- Deny direct access to public, anon, and authenticated
revoke all on table public.user_phone_identities from public, anon, authenticated;

-- Grant required DML to service_role only
grant select, insert, update, delete on table public.user_phone_identities to service_role;
revoke truncate, references, trigger on table public.user_phone_identities from service_role;

-- Index for phone lookups
create index if not exists idx_user_phone_identities_phone
  on public.user_phone_identities (phone_number);

-- ============================================================================
-- 2. Safe Backfill of Existing Active Staff Identities
-- ============================================================================
do $$
declare
  v_cm record;
  v_clean_phone text;
  v_dup_count int;
  v_invalid_count int;
begin
  -- Validate phone numbers for all committee members
  for v_cm in
    select id, user_id, phone_number
      from public.committee_members
     where user_id is not null
  loop
    -- Normalization logic: strip non-digits, handle 10, 11 (0-prefix), 12 (91-prefix), 13 (091-prefix)
    v_clean_phone := regexp_replace(v_cm.phone_number, '\D', '', 'g');
    if length(v_clean_phone) = 11 and v_clean_phone like '0%' then
      v_clean_phone := substr(v_clean_phone, 2);
    elsif length(v_clean_phone) = 12 and v_clean_phone like '91%' then
      v_clean_phone := substr(v_clean_phone, 3);
    elsif length(v_clean_phone) = 13 and v_clean_phone like '091%' then
      v_clean_phone := substr(v_clean_phone, 4);
    end if;

    if v_clean_phone !~ '^[6-9][0-9]{9}$' then
      raise exception 'Cannot backfill user_phone_identities: invalid phone number "%" on committee_member %',
        v_cm.phone_number, v_cm.id;
    end if;

    -- Check if user already exists in user_phone_identities
    if exists (select 1 from public.user_phone_identities where user_id = v_cm.user_id) then
      continue;
    end if;

    -- Check for duplicate phone across different user_ids
    if exists (select 1 from public.user_phone_identities where phone_number = v_clean_phone and user_id <> v_cm.user_id) then
      raise exception 'Cannot backfill user_phone_identities: duplicate phone number "%" detected',
        v_clean_phone;
    end if;

    insert into public.user_phone_identities (user_id, phone_number)
    values (v_cm.user_id, v_clean_phone)
    on conflict (user_id) do nothing;
  end loop;
end;
$$;

-- ============================================================================
-- 3. Create public.household_registration_operations
-- ============================================================================
create table if not exists public.household_registration_operations (
  id uuid primary key default gen_random_uuid(),
  operation_uuid uuid not null unique default gen_random_uuid(),
  mahall_house_number text not null,
  phone_number text not null,
  auth_user_id uuid references auth.users (id) on delete set null,
  house_id uuid references public.houses (id) on delete set null,
  status text not null check (
    status in ('initiated', 'failed', 'auth_created', 'completed', 'compensated', 'compensation_failed')
  ),
  error_code text null,
  ip_address text null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Enable RLS immediately
alter table public.household_registration_operations enable row level security;

-- Deny direct access to public, anon, and authenticated
revoke all on table public.household_registration_operations from public, anon, authenticated;

-- Grant required DML to service_role only
grant select, insert, update, delete on table public.household_registration_operations to service_role;
revoke truncate, references, trigger on table public.household_registration_operations from service_role;

-- Indexes for audit, rate limiting, and compensation tracking
create index if not exists idx_registration_ops_phone_created
  on public.household_registration_operations (phone_number, created_at desc);

create index if not exists idx_registration_ops_ip_created
  on public.household_registration_operations (ip_address, created_at desc);

create index if not exists idx_registration_ops_house
  on public.household_registration_operations (mahall_house_number);

create index if not exists idx_registration_ops_house_created
  on public.household_registration_operations (mahall_house_number, created_at desc);

-- ============================================================================
-- 3.5. Create public.pending_auth_cleanups
-- ============================================================================
create table if not exists public.pending_auth_cleanups (
  id uuid primary key default gen_random_uuid(),
  auth_user_id uuid not null,
  house_id uuid references public.houses (id) on delete set null,
  reason text not null check (reason in ('household_removal', 'house_archived', 'claim_compensation')),
  status text not null default 'pending' check (status in ('pending', 'completed', 'failed')),
  error_message text null,
  attempts integer not null default 0,
  last_attempt_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.pending_auth_cleanups
  add column if not exists attempts integer not null default 0,
  add column if not exists last_attempt_at timestamptz;

alter table public.pending_auth_cleanups enable row level security;
revoke all on table public.pending_auth_cleanups from public, anon, authenticated;
grant select, insert, update, delete on table public.pending_auth_cleanups to service_role;
revoke truncate, references, trigger on table public.pending_auth_cleanups from service_role;

create index if not exists idx_pending_auth_cleanups_house
  on public.pending_auth_cleanups (house_id, status);

create index if not exists idx_pending_auth_cleanups_user
  on public.pending_auth_cleanups (auth_user_id, status);

-- ============================================================================
-- 3.6. Concurrency-Safe Database-Side Rate Limiter: check_and_record_registration_attempt
-- ============================================================================
create or replace function public.check_and_record_registration_attempt(
  p_phone_number text,
  p_mahall_house_number text,
  p_ip_address text,
  p_window_minutes int default 15,
  p_max_phone_attempts int default 5,
  p_max_house_attempts int default 5
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_clean_phone text;
  v_clean_house text;
  v_window_minutes int;
  v_max_phone_attempts int;
  v_max_house_attempts int;
  v_attempt_at timestamptz;
  v_window_start timestamptz;
  v_phone_lock bigint;
  v_house_lock bigint;
  v_phone_attempts int;
  v_house_attempts int;
  v_op_uuid uuid := gen_random_uuid();
begin
  -- 1. Input sanitization and validation
  v_clean_phone := trim(coalesce(p_phone_number, ''));
  v_clean_house := trim(upper(coalesce(p_mahall_house_number, '')));

  if v_clean_phone = '' or v_clean_house = '' then
    return jsonb_build_object(
      'allowed', false,
      'reason', 'invalid_input'
    );
  end if;

  if not (v_clean_phone ~ '^[6-9][0-9]{9}$') then
    return jsonb_build_object(
      'allowed', false,
      'reason', 'invalid_phone_format'
    );
  end if;

  v_window_minutes := greatest(coalesce(p_window_minutes, 15), 1);
  v_max_phone_attempts := greatest(coalesce(p_max_phone_attempts, 5), 1);
  v_max_house_attempts := greatest(coalesce(p_max_house_attempts, 5), 1);

  -- 2. Generate 64-bit advisory lock keys in distinct 32-bit namespaces:
  --    Namespace 2101 for normalized phone identity
  --    Namespace 2102 for normalized official Mahall house identity
  v_phone_lock := (2101::bigint << 32) | (pg_catalog.hashtext('phone:' || v_clean_phone)::bigint & 4294967295::bigint);
  v_house_lock := (2102::bigint << 32) | (pg_catalog.hashtext('house:' || v_clean_house)::bigint & 4294967295::bigint);

  -- 3. Acquire transaction-level advisory locks in deterministic ascending order
  --    to serialize concurrent requests and eliminate any possibility of deadlock
  if v_phone_lock <= v_house_lock then
    perform pg_catalog.pg_advisory_xact_lock(v_phone_lock);
    if v_phone_lock <> v_house_lock then
      perform pg_catalog.pg_advisory_xact_lock(v_house_lock);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(v_house_lock);
    perform pg_catalog.pg_advisory_xact_lock(v_phone_lock);
  end if;

  -- 4. Establish current attempt timestamp and sliding window after acquiring locks
  v_attempt_at := pg_catalog.clock_timestamp();
  v_window_start := v_attempt_at - pg_catalog.make_interval(mins => v_window_minutes);

  -- 5. Count recent attempts under lock protection.
  --    Exclude rejected rate-limit attempts ('rate_limit_exceeded') so that repeated
  --    attempts while locked out do not indefinitely extend the lockout period.
  select count(*)
    into v_phone_attempts
    from public.household_registration_operations
   where phone_number = v_clean_phone
     and created_at >= v_window_start
     and (error_code is null or error_code <> 'rate_limit_exceeded');

  select count(*)
    into v_house_attempts
    from public.household_registration_operations
   where mahall_house_number = v_clean_house
     and created_at >= v_window_start
     and (error_code is null or error_code <> 'rate_limit_exceeded');

  -- 6. Enforce limits: 5 attempts per phone and 5 attempts per house in 15 minutes
  if v_phone_attempts >= v_max_phone_attempts or
     v_house_attempts >= v_max_house_attempts then
    -- Durably record the rejected attempt for administrative auditing.
    -- IP address is recorded as audit metadata only; caller-supplied IP headers are not trusted for enforcement.
    insert into public.household_registration_operations (
      operation_uuid,
      mahall_house_number,
      phone_number,
      ip_address,
      status,
      error_code,
      created_at,
      updated_at
    )
    values (
      v_op_uuid,
      v_clean_house,
      v_clean_phone,
      p_ip_address,
      'failed',
      'rate_limit_exceeded',
      v_attempt_at,
      v_attempt_at
    );

    return jsonb_build_object(
      'allowed', false,
      'reason', 'rate_limit_exceeded',
      'operation_uuid', v_op_uuid
    );
  end if;

  -- 7. Record the initiated operation under lock
  insert into public.household_registration_operations (
    operation_uuid,
    mahall_house_number,
    phone_number,
    ip_address,
    status,
    created_at,
    updated_at
  )
  values (
    v_op_uuid,
    v_clean_house,
    v_clean_phone,
    p_ip_address,
    'initiated',
    v_attempt_at,
    v_attempt_at
  );

  return jsonb_build_object(
    'allowed', true,
    'operation_uuid', v_op_uuid
  );
end;
$$;

revoke all on function public.check_and_record_registration_attempt(text, text, text, int, int, int) from public, anon, authenticated;
grant execute on function public.check_and_record_registration_attempt(text, text, text, int, int, int) to service_role;

-- ============================================================================
-- 4. Atomic Function: claim_household_for_user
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

  -- 7. Update public.houses to pending claimed state
  update public.houses
     set phone_number = v_clean_phone,
         status = 'pending',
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
    'status', 'pending'
  );
end;
$$;

revoke all on function public.claim_household_for_user(uuid, uuid, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.claim_household_for_user(uuid, uuid, text, text, text, text, text) to service_role;

-- ============================================================================
-- 5. Atomic Function: release_household_claim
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

  -- 4. Remove household application data (approvals, members, details, mapping)
  delete from public.approvals where house_id = p_target_house_id;
  delete from public.members where house_id = p_target_house_id;
  delete from public.house_details where house_id = p_target_house_id;
  delete from public.household_users where house_id = p_target_house_id;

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
-- 6. Atomic Function: archive_house_safely
-- ============================================================================
create or replace function public.archive_house_safely(
  p_target_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_release_result jsonb;
begin
  if p_target_house_id is null then
    raise exception 'Missing target_house_id';
  end if;

  -- Release any active household data first
  v_release_result := public.release_household_claim(p_target_house_id);

  -- If a pending cleanup was created for this release, update reason to house_archived
  if (v_release_result->>'auth_user_id') is not null then
    update public.pending_auth_cleanups
       set reason = 'house_archived'
     where house_id = p_target_house_id
       and auth_user_id = (v_release_result->>'auth_user_id')::uuid
       and status = 'pending';
  end if;

  -- Set status to archived
  update public.houses
     set status = 'archived',
         is_approved = false
   where id = p_target_house_id;

  return jsonb_build_object(
    'success', true,
    'house_id', p_target_house_id,
    'status', 'archived',
    'release_details', v_release_result
  );
end;
$$;

revoke all on function public.archive_house_safely(uuid) from public, anon, authenticated;
grant execute on function public.archive_house_safely(uuid) to service_role;

-- ============================================================================
-- 7. Verification Assertions
-- ============================================================================
do $$
begin
  -- Assertion 1: RLS enabled in pg_catalog.pg_class for all three tables
  if not exists (
    select 1
      from pg_catalog.pg_class c
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and c.relname = 'user_phone_identities'
       and c.relrowsecurity = true
  ) then
    raise exception 'Security assertion failed: user_phone_identities RLS is not enabled';
  end if;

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

  if not exists (
    select 1
      from pg_catalog.pg_class c
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and c.relname = 'pending_auth_cleanups'
       and c.relrowsecurity = true
  ) then
    raise exception 'Security assertion failed: pending_auth_cleanups RLS is not enabled';
  end if;

  -- Assertion 2: user_phone_identities permissions
  -- service_role has SELECT, INSERT, UPDATE, DELETE
  -- anon and authenticated have none of SELECT, INSERT, UPDATE, DELETE
  if not has_table_privilege('service_role', 'public.user_phone_identities', 'SELECT') or
     not has_table_privilege('service_role', 'public.user_phone_identities', 'INSERT') or
     not has_table_privilege('service_role', 'public.user_phone_identities', 'UPDATE') or
     not has_table_privilege('service_role', 'public.user_phone_identities', 'DELETE') or
     has_table_privilege('anon', 'public.user_phone_identities', 'SELECT') or
     has_table_privilege('anon', 'public.user_phone_identities', 'INSERT') or
     has_table_privilege('anon', 'public.user_phone_identities', 'UPDATE') or
     has_table_privilege('anon', 'public.user_phone_identities', 'DELETE') or
     has_table_privilege('authenticated', 'public.user_phone_identities', 'SELECT') or
     has_table_privilege('authenticated', 'public.user_phone_identities', 'INSERT') or
     has_table_privilege('authenticated', 'public.user_phone_identities', 'UPDATE') or
     has_table_privilege('authenticated', 'public.user_phone_identities', 'DELETE') then
    raise exception 'Security assertion failed: user_phone_identities permissions incorrect';
  end if;

  -- Assertion 3: household_registration_operations permissions
  -- service_role has SELECT, INSERT, UPDATE, DELETE
  -- anon and authenticated have none of SELECT, INSERT, UPDATE, DELETE
  if not has_table_privilege('service_role', 'public.household_registration_operations', 'SELECT') or
     not has_table_privilege('service_role', 'public.household_registration_operations', 'INSERT') or
     not has_table_privilege('service_role', 'public.household_registration_operations', 'UPDATE') or
     not has_table_privilege('service_role', 'public.household_registration_operations', 'DELETE') or
     has_table_privilege('anon', 'public.household_registration_operations', 'SELECT') or
     has_table_privilege('anon', 'public.household_registration_operations', 'INSERT') or
     has_table_privilege('anon', 'public.household_registration_operations', 'UPDATE') or
     has_table_privilege('anon', 'public.household_registration_operations', 'DELETE') or
     has_table_privilege('authenticated', 'public.household_registration_operations', 'SELECT') or
     has_table_privilege('authenticated', 'public.household_registration_operations', 'INSERT') or
     has_table_privilege('authenticated', 'public.household_registration_operations', 'UPDATE') or
     has_table_privilege('authenticated', 'public.household_registration_operations', 'DELETE') then
    raise exception 'Security assertion failed: household_registration_operations permissions incorrect';
  end if;

  -- Assertion 4: pending_auth_cleanups permissions
  -- service_role has SELECT, INSERT, UPDATE, DELETE
  -- anon and authenticated have none of SELECT, INSERT, UPDATE, DELETE
  if not has_table_privilege('service_role', 'public.pending_auth_cleanups', 'SELECT') or
     not has_table_privilege('service_role', 'public.pending_auth_cleanups', 'INSERT') or
     not has_table_privilege('service_role', 'public.pending_auth_cleanups', 'UPDATE') or
     not has_table_privilege('service_role', 'public.pending_auth_cleanups', 'DELETE') or
     has_table_privilege('anon', 'public.pending_auth_cleanups', 'SELECT') or
     has_table_privilege('anon', 'public.pending_auth_cleanups', 'INSERT') or
     has_table_privilege('anon', 'public.pending_auth_cleanups', 'UPDATE') or
     has_table_privilege('anon', 'public.pending_auth_cleanups', 'DELETE') or
     has_table_privilege('authenticated', 'public.pending_auth_cleanups', 'SELECT') or
     has_table_privilege('authenticated', 'public.pending_auth_cleanups', 'INSERT') or
     has_table_privilege('authenticated', 'public.pending_auth_cleanups', 'UPDATE') or
     has_table_privilege('authenticated', 'public.pending_auth_cleanups', 'DELETE') then
    raise exception 'Security assertion failed: pending_auth_cleanups permissions incorrect';
  end if;

  -- Assertion 5: atomic functions denied to anon/authenticated, granted to service_role
  if has_function_privilege('anon', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') then
    raise exception 'Security assertion failed: claim_household_for_user permissions incorrect';
  end if;

  if has_function_privilege('anon', 'public.check_and_record_registration_attempt(text, text, text, int, int, int)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.check_and_record_registration_attempt(text, text, text, int, int, int)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.check_and_record_registration_attempt(text, text, text, int, int, int)', 'EXECUTE') then
    raise exception 'Security assertion failed: check_and_record_registration_attempt permissions incorrect';
  end if;

  if has_function_privilege('anon', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.release_household_claim(uuid)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.release_household_claim(uuid)', 'EXECUTE') then
    raise exception 'Security assertion failed: release_household_claim permissions incorrect';
  end if;

  if has_function_privilege('anon', 'public.archive_house_safely(uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.archive_house_safely(uuid)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.archive_house_safely(uuid)', 'EXECUTE') then
    raise exception 'Security assertion failed: archive_house_safely permissions incorrect';
  end if;
end;
$$;

commit;
