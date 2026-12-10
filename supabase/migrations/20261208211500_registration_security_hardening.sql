-- ============================================================================
-- Migration: 20261208211500_registration_security_hardening.sql
-- Description: Hardens public household self-registration security and scale:
--   1. Adds short-retention IP rate-limiting storage
--      (public.registration_ip_rate_limits) with non-blocking incremental cleanup
--      and enforces per-IP limits inside check_and_record_registration_attempt
--      alongside existing phone and canonical house-number limits.
--   2. Clears legacy IP addresses retained on household_registration_operations
--      after migrating any active 15-minute window entries, preventing
--      indefinite retention of client IP metadata.
--   3. Adds O(1) indexed recovery RPC lookup_auth_user_for_registration_recovery
--      to eliminate the 500-user listUsers pagination ceiling while preserving
--      idempotency and preventing duplicate Auth accounts.
--   4. Adds O(1) canonical house lookup RPC find_house_by_canonical_number
--      matching idx_houses_canonical_house_number ((upper(trim(mahall_house_number)))).
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- ============================================================================
-- 1. Short-Retention IP Rate-Limit Table
-- ============================================================================
create table if not exists public.registration_ip_rate_limits (
  id uuid primary key default pg_catalog.gen_random_uuid(),
  ip_address text not null,
  created_at timestamptz not null default pg_catalog.clock_timestamp()
);

alter table public.registration_ip_rate_limits enable row level security;

revoke all on table public.registration_ip_rate_limits
  from public, anon, authenticated;
grant select, insert, delete on table public.registration_ip_rate_limits
  to service_role;
revoke truncate, references, trigger on table public.registration_ip_rate_limits
  from service_role;

create index if not exists idx_registration_ip_rate_limits_ip_created
  on public.registration_ip_rate_limits (ip_address, created_at desc);

create index if not exists idx_registration_ip_rate_limits_created
  on public.registration_ip_rate_limits (created_at asc);

-- ============================================================================
-- 2. Strict IP Canonicalizer (Private Helper)
-- ============================================================================
create or replace function public.normalize_registration_ip(
  p_ip text
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_raw text;
  v_inet pg_catalog.inet;
  v_host text;
  v_prefix text;
  v_high_word int;
  v_low_word int;
begin
  if p_ip is null then
    return null;
  end if;

  v_raw := pg_catalog.btrim(p_ip);
  if v_raw = '' or pg_catalog.length(v_raw) > 45 then
    return null;
  end if;

  -- Reject CIDR prefixes, port/zone markers, whitespace, or multi-value headers
  if pg_catalog.strpos(v_raw, '/') > 0 or
     pg_catalog.strpos(v_raw, '%') > 0 or
     pg_catalog.strpos(v_raw, ',') > 0 or
     v_raw ~ '\s' then
    return null;
  end if;

  begin
    v_inet := v_raw::pg_catalog.inet;
  exception
    when others then
      return null;
  end;

  v_host := pg_catalog.lower(pg_catalog.host(v_inet));
  v_prefix := '::ffff:';

  if pg_catalog.left(v_host, pg_catalog.length(v_prefix)) = v_prefix then
    v_raw := pg_catalog.substr(v_host, pg_catalog.length(v_prefix) + 1);
    if v_raw ~ '^([0-9]{1,3}\.){3}[0-9]{1,3}$' then
      return v_raw;
    end if;
    if v_raw ~ '^[0-9a-f]{1,4}:[0-9a-f]{1,4}$' then
      v_high_word := ('x' || pg_catalog.lpad(pg_catalog.split_part(v_raw, ':', 1), 4, '0'))::bit(16)::int;
      v_low_word := ('x' || pg_catalog.lpad(pg_catalog.split_part(v_raw, ':', 2), 4, '0'))::bit(16)::int;
      return ((v_high_word >> 8) & 255)::text || '.' ||
             (v_high_word & 255)::text || '.' ||
             ((v_low_word >> 8) & 255)::text || '.' ||
             (v_low_word & 255)::text;
    end if;
  end if;

  return v_host;
end;
$$;

revoke all on function public.normalize_registration_ip(text)
  from public, anon, authenticated, service_role;

-- Backfill only currently active 15-minute window IPs cleanly and purge stored IP PII
-- from long-lived household_registration_operations audit rows.
insert into public.registration_ip_rate_limits (ip_address, created_at)
select public.normalize_registration_ip(hro.ip_address), hro.created_at
  from public.household_registration_operations as hro
 where hro.ip_address is not null
   and hro.created_at >= pg_catalog.clock_timestamp() - interval '15 minutes'
   and (hro.error_code is null or hro.error_code <> 'rate_limit_exceeded')
   and public.normalize_registration_ip(hro.ip_address) is not null;

update public.household_registration_operations
   set ip_address = null
 where ip_address is not null;

-- ============================================================================
-- 3. Short-Retention Pruning Helper (service_role only)
-- ============================================================================
create or replace function public.prune_expired_registration_ip_records(
  p_retention_minutes int default 60,
  p_batch_size int default 500
)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_retention_minutes int;
  v_batch_size int;
  v_cutoff timestamptz;
  v_deleted_count int := 0;
begin
  v_retention_minutes := greatest(coalesce(p_retention_minutes, 60), 15);
  v_batch_size := greatest(least(coalesce(p_batch_size, 500), 5000), 1);
  v_cutoff := pg_catalog.clock_timestamp() - pg_catalog.make_interval(mins => v_retention_minutes);

  delete from public.registration_ip_rate_limits
   where id in (
     select r.id
       from public.registration_ip_rate_limits as r
      where r.created_at < v_cutoff
      order by r.created_at asc
      limit v_batch_size
        for update skip locked
   );

  get diagnostics v_deleted_count = row_count;
  return v_deleted_count;
end;
$$;

revoke all on function public.prune_expired_registration_ip_records(int, int)
  from public, anon, authenticated;
grant execute on function public.prune_expired_registration_ip_records(int, int)
  to service_role;

-- ============================================================================
-- 4. Concurrency-Safe Rate Limiter: Phone + House + Trusted Client IP
-- ============================================================================
-- Replace old 6-arg signature cleanly to prevent PostgREST overload ambiguity (PGRST203).
drop function if exists public.check_and_record_registration_attempt(
  text,
  text,
  text,
  int,
  int,
  int
);

create or replace function public.check_and_record_registration_attempt(
  p_phone_number text,
  p_mahall_house_number text,
  p_ip_address text,
  p_window_minutes int default 15,
  p_max_phone_attempts int default 5,
  p_max_house_attempts int default 5,
  p_max_ip_attempts int default 20
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_clean_phone text;
  v_clean_house text;
  v_clean_ip text;
  v_window_minutes int;
  v_max_phone_attempts int;
  v_max_house_attempts int;
  v_max_ip_attempts int;
  v_ip_retention_minutes int;
  v_attempt_at timestamptz;
  v_window_start timestamptz;
  v_retention_cutoff timestamptz;
  v_phone_lock bigint;
  v_house_lock bigint;
  v_ip_lock bigint;
  v_lock_key bigint;
  v_ip_attempts int := 0;
  v_phone_attempts int := 0;
  v_house_attempts int := 0;
  v_op_uuid uuid := pg_catalog.gen_random_uuid();
begin
  -- 1. Sanitize & validate inputs
  v_clean_phone := pg_catalog.btrim(coalesce(p_phone_number, ''));
  v_clean_house := pg_catalog.upper(pg_catalog.btrim(coalesce(p_mahall_house_number, '')));
  v_clean_ip := public.normalize_registration_ip(p_ip_address);

  if v_clean_phone = '' or v_clean_house = '' then
    return pg_catalog.jsonb_build_object(
      'allowed', false,
      'reason', 'invalid_input'
    );
  end if;

  if v_clean_phone !~ '^[6-9][0-9]{9}$' then
    return pg_catalog.jsonb_build_object(
      'allowed', false,
      'reason', 'invalid_phone_format'
    );
  end if;

  if v_clean_ip is null then
    return pg_catalog.jsonb_build_object(
      'allowed', false,
      'reason', 'invalid_client_ip'
    );
  end if;

  v_window_minutes := greatest(least(coalesce(p_window_minutes, 15), 1440), 1);
  v_max_phone_attempts := greatest(coalesce(p_max_phone_attempts, 5), 1);
  v_max_house_attempts := greatest(coalesce(p_max_house_attempts, 5), 1);
  v_max_ip_attempts := greatest(coalesce(p_max_ip_attempts, 20), 1);
  v_ip_retention_minutes := greatest(v_window_minutes * 2, 60);

  -- 2. Generate 64-bit advisory lock keys across distinct namespaces:
  --    2101: normalized phone, 2102: canonical house number, 2103: canonical IP
  v_phone_lock := (2101::bigint << 32) | (pg_catalog.hashtext('phone:' || v_clean_phone)::bigint & 4294967295::bigint);
  v_house_lock := (2102::bigint << 32) | (pg_catalog.hashtext('house:' || v_clean_house)::bigint & 4294967295::bigint);
  v_ip_lock := (2103::bigint << 32) | (pg_catalog.hashtext('ip:' || v_clean_ip)::bigint & 4294967295::bigint);

  -- 3. Acquire unique locks in deterministic ascending order to eliminate deadlocks
  for v_lock_key in
    select distinct k
      from pg_catalog.unnest(array[v_phone_lock, v_house_lock, v_ip_lock]) as k
     order by k asc
  loop
    perform pg_catalog.pg_advisory_xact_lock(v_lock_key);
  end loop;

  -- 4. Establish attempt window after acquiring locks
  v_attempt_at := pg_catalog.clock_timestamp();
  v_window_start := v_attempt_at - pg_catalog.make_interval(mins => v_window_minutes);
  v_retention_cutoff := v_attempt_at - pg_catalog.make_interval(mins => v_ip_retention_minutes);

  -- 5. Bounded opportunistic pruning of expired short-lived IP records (non-blocking)
  delete from public.registration_ip_rate_limits
   where id in (
     select r.id
       from public.registration_ip_rate_limits as r
      where r.created_at < v_retention_cutoff
      order by r.created_at asc
      limit 200
        for update skip locked
   );

  -- 6. Count recent attempts under advisory lock protection
  select count(*)::int
    into v_ip_attempts
    from public.registration_ip_rate_limits
   where ip_address = v_clean_ip
     and created_at >= v_window_start;

  if v_ip_attempts >= v_max_ip_attempts then
    -- Do not append rejected rows to household_registration_operations or extend lockouts
    return pg_catalog.jsonb_build_object(
      'allowed', false,
      'reason', 'rate_limit_exceeded',
      'limit_scope', 'ip'
    );
  end if;

  -- Record IP attempt inside short-retention rate-limit table before phone/house checks
  -- so repeated enumeration across distinct targets from one IP hits the per-IP limit.
  insert into public.registration_ip_rate_limits (
    ip_address,
    created_at
  )
  values (
    v_clean_ip,
    v_attempt_at
  );

  select count(*)::int
    into v_phone_attempts
    from public.household_registration_operations
   where phone_number = v_clean_phone
     and created_at >= v_window_start
     and (error_code is null or error_code <> 'rate_limit_exceeded');

  select count(*)::int
    into v_house_attempts
    from public.household_registration_operations
   where mahall_house_number = v_clean_house
     and created_at >= v_window_start
     and (error_code is null or error_code <> 'rate_limit_exceeded');

  if v_phone_attempts >= v_max_phone_attempts or
     v_house_attempts >= v_max_house_attempts then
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
      null,
      'failed',
      'rate_limit_exceeded',
      v_attempt_at,
      v_attempt_at
    );

    return pg_catalog.jsonb_build_object(
      'allowed', false,
      'reason', 'rate_limit_exceeded',
      'limit_scope', case
        when v_phone_attempts >= v_max_phone_attempts then 'phone'
        else 'house'
      end,
      'operation_uuid', v_op_uuid
    );
  end if;

  -- 7. Record initiated operation (without retaining raw IP PII)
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
    null,
    'initiated',
    v_attempt_at,
    v_attempt_at
  );

  return pg_catalog.jsonb_build_object(
    'allowed', true,
    'operation_uuid', v_op_uuid
  );
end;
$$;

revoke all on function public.check_and_record_registration_attempt(
  text, text, text, int, int, int, int
) from public, anon, authenticated;
grant execute on function public.check_and_record_registration_attempt(
  text, text, text, int, int, int, int
) to service_role;

-- ============================================================================
-- 5. O(1) Canonical House Lookup RPC
-- ============================================================================
create or replace function public.find_house_by_canonical_number(
  p_mahall_house_number text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_clean_house text;
  v_house record;
begin
  v_clean_house := pg_catalog.upper(pg_catalog.btrim(coalesce(p_mahall_house_number, '')));
  if v_clean_house = '' then
    return null;
  end if;

  -- Expression matches idx_houses_canonical_house_number on public.houses
  select h.id,
         h.mahall_house_number,
         h.status,
         h.phone_number
    into v_house
    from public.houses as h
   where pg_catalog.upper(pg_catalog.btrim(h.mahall_house_number)) = v_clean_house
   limit 1;

  if not found then
    return null;
  end if;

  return pg_catalog.jsonb_build_object(
    'id', v_house.id,
    'mahall_house_number', v_house.mahall_house_number,
    'status', v_house.status,
    'phone_number', v_house.phone_number
  );
end;
$$;

revoke all on function public.find_house_by_canonical_number(text)
  from public, anon, authenticated;
grant execute on function public.find_house_by_canonical_number(text)
  to service_role;

-- ============================================================================
-- 6. O(1) Ambiguous Auth-Creation Recovery Lookup RPC
-- ============================================================================
create or replace function public.lookup_auth_user_for_registration_recovery(
  p_operation_uuid uuid,
  p_phone_number text,
  p_canonical_email text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_clean_phone text;
  v_canonical_email text;
  v_legacy_staff_email text;
  v_op record;
  v_existing_identity_user uuid;
  v_existing_house_id uuid;
  v_auth_user record;
  v_reg_op_uuid text;
begin
  if p_operation_uuid is null then
    return pg_catalog.jsonb_build_object(
      'outcome', 'invalid_input',
      'auth_user_id', null,
      'matches_operation', false
    );
  end if;

  v_clean_phone := pg_catalog.btrim(coalesce(p_phone_number, ''));
  if v_clean_phone !~ '^[6-9][0-9]{9}$' then
    return pg_catalog.jsonb_build_object(
      'outcome', 'invalid_input',
      'auth_user_id', null,
      'matches_operation', false
    );
  end if;

  v_canonical_email := pg_catalog.lower(pg_catalog.btrim(coalesce(p_canonical_email, '')));
  if v_canonical_email = '' or v_canonical_email <> (v_clean_phone || '@accounts.ramapuram-mahall.local') then
    v_canonical_email := v_clean_phone || '@accounts.ramapuram-mahall.local';
  end if;
  v_legacy_staff_email := v_clean_phone || '@staff.ramapuram-mahall.local';

  -- Bind recovery tightly to an existing operation row for the same phone number
  select hro.operation_uuid, hro.phone_number, hro.auth_user_id, hro.status
    into v_op
    from public.household_registration_operations as hro
   where hro.operation_uuid = p_operation_uuid
   limit 1;

  if not found or v_op.phone_number <> v_clean_phone then
    return pg_catalog.jsonb_build_object(
      'outcome', 'invalid_operation',
      'auth_user_id', null,
      'matches_operation', false
    );
  end if;

  -- 1. Fast indexed check for any active user in auth.users by canonical email
  select u.id,
         u.email,
         (u.raw_user_meta_data ->> 'registration_operation_uuid') as reg_op_uuid
    into v_auth_user
    from auth.users as u
   where u.deleted_at is null
     and u.email = v_canonical_email
   limit 1;

  if not found then
    select u.id,
           u.email,
           (u.raw_user_meta_data ->> 'registration_operation_uuid') as reg_op_uuid
      into v_auth_user
      from auth.users as u
     where u.deleted_at is null
       and pg_catalog.lower(u.email) = v_canonical_email
     limit 1;
  end if;

  if found then
    v_reg_op_uuid := pg_catalog.lower(pg_catalog.btrim(coalesce(v_auth_user.reg_op_uuid, '')));
    if v_reg_op_uuid = p_operation_uuid::text or v_op.auth_user_id = v_auth_user.id then
      return pg_catalog.jsonb_build_object(
        'outcome', 'matched_operation',
        'auth_user_id', v_auth_user.id,
        'matches_operation', true
      );
    end if;

    return pg_catalog.jsonb_build_object(
      'outcome', 'duplicate_identity',
      'auth_user_id', null,
      'matches_operation', false
    );
  end if;

  -- 2. Check legacy staff email alias in auth.users
  select u.id
    into v_auth_user
    from auth.users as u
   where u.deleted_at is null
     and (u.email = v_legacy_staff_email or pg_catalog.lower(u.email) = v_legacy_staff_email)
   limit 1;

  if found then
    return pg_catalog.jsonb_build_object(
      'outcome', 'duplicate_identity',
      'auth_user_id', null,
      'matches_operation', false
    );
  end if;

  -- 3. Check concurrent DB identity/house completion in user_phone_identities and houses
  select upi.user_id
    into v_existing_identity_user
    from public.user_phone_identities as upi
   where upi.phone_number = v_clean_phone
   limit 1;

  if found then
    if v_op.auth_user_id is not null and v_existing_identity_user = v_op.auth_user_id then
      return pg_catalog.jsonb_build_object(
        'outcome', 'matched_operation',
        'auth_user_id', v_existing_identity_user,
        'matches_operation', true
      );
    end if;

    return pg_catalog.jsonb_build_object(
      'outcome', 'duplicate_identity',
      'auth_user_id', null,
      'matches_operation', false
    );
  end if;

  select h.id
    into v_existing_house_id
    from public.houses as h
   where h.phone_number = v_clean_phone
   limit 1;

  if found then
    return pg_catalog.jsonb_build_object(
      'outcome', 'duplicate_identity',
      'auth_user_id', null,
      'matches_operation', false
    );
  end if;

  return pg_catalog.jsonb_build_object(
    'outcome', 'not_found',
    'auth_user_id', null,
    'matches_operation', false
  );
end;
$$;

revoke all on function public.lookup_auth_user_for_registration_recovery(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.lookup_auth_user_for_registration_recovery(uuid, text, text)
  to service_role;

-- ============================================================================
-- 7. Ownership Alignment & Post-Migration Assertions
-- ============================================================================
do $ownership$
declare
  v_owner_name text;
begin
  select pg_catalog.pg_get_userbyid(p.proowner)
    into v_owner_name
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)'
   );

  if v_owner_name is null then
    raise exception 'Could not determine established registration RPC owner';
  end if;

  execute pg_catalog.format(
    'alter table public.registration_ip_rate_limits owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.normalize_registration_ip(text) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.prune_expired_registration_ip_records(int, int) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.check_and_record_registration_attempt(text, text, text, int, int, int, int) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.find_house_by_canonical_number(text) owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.lookup_auth_user_for_registration_recovery(uuid, text, text) owner to %I',
    v_owner_name
  );
end;
$ownership$;

do $postconditions$
declare
  v_overload_count int;
  v_fn_sig text;
  v_proc record;
  v_recovery_owner text;
begin
  -- Assertion 1: registration_ip_rate_limits RLS & privileges
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.registration_ip_rate_limits'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Postcondition failed: RLS disabled on public.registration_ip_rate_limits';
  end if;

  if has_table_privilege('anon', 'public.registration_ip_rate_limits', 'SELECT') or
     has_table_privilege('anon', 'public.registration_ip_rate_limits', 'INSERT') or
     has_table_privilege('anon', 'public.registration_ip_rate_limits', 'DELETE') or
     has_table_privilege('authenticated', 'public.registration_ip_rate_limits', 'SELECT') or
     has_table_privilege('authenticated', 'public.registration_ip_rate_limits', 'INSERT') or
     has_table_privilege('authenticated', 'public.registration_ip_rate_limits', 'DELETE') or
     not has_table_privilege('service_role', 'public.registration_ip_rate_limits', 'SELECT') or
     not has_table_privilege('service_role', 'public.registration_ip_rate_limits', 'INSERT') or
     not has_table_privilege('service_role', 'public.registration_ip_rate_limits', 'DELETE') then
    raise exception 'Postcondition failed: table privileges incorrect on public.registration_ip_rate_limits';
  end if;

  -- Assertion 2: Single check_and_record_registration_attempt signature (no overload ambiguity)
  select count(*)
    into v_overload_count
    from pg_catalog.pg_proc as p
    join pg_catalog.pg_namespace as n
      on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname = 'check_and_record_registration_attempt';

  if v_overload_count <> 1 then
    raise exception 'Postcondition failed: expected single check_and_record_registration_attempt signature, got %', v_overload_count;
  end if;

  -- Assertion 3: Execute grants and SECURITY DEFINER/search_path hardening
  foreach v_fn_sig in array array[
    'public.prune_expired_registration_ip_records(integer, integer)',
    'public.check_and_record_registration_attempt(text, text, text, integer, integer, integer, integer)',
    'public.find_house_by_canonical_number(text)',
    'public.lookup_auth_user_for_registration_recovery(uuid, text, text)'
  ] loop
    if has_function_privilege('anon', v_fn_sig, 'EXECUTE') or
       has_function_privilege('authenticated', v_fn_sig, 'EXECUTE') or
       not has_function_privilege('service_role', v_fn_sig, 'EXECUTE') then
      raise exception 'Postcondition failed: execute privileges incorrect for %', v_fn_sig;
    end if;

    select p.prosecdef, p.proconfig
      into v_proc
      from pg_catalog.pg_proc as p
     where p.oid = pg_catalog.to_regprocedure(v_fn_sig);

    if not found or
       v_proc.prosecdef is distinct from true or
       v_proc.proconfig is null or
       not (v_proc.proconfig @> array['search_path=""']::text[]) then
      raise exception 'Postcondition failed: SECURITY DEFINER or search_path invalid on %', v_fn_sig;
    end if;
  end loop;

  -- Assertion 4: owner of lookup_auth_user_for_registration_recovery must hold SELECT on auth.users.
  select pg_catalog.pg_get_userbyid(p.proowner)
    into v_recovery_owner
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.lookup_auth_user_for_registration_recovery(uuid, text, text)'
   );

  if v_recovery_owner is null or
     not pg_catalog.has_table_privilege(v_recovery_owner, 'auth.users', 'SELECT') then
    raise exception 'Postcondition failed: owner % of lookup_auth_user_for_registration_recovery lacks SELECT privilege on auth.users',
      coalesce(v_recovery_owner, '<missing>');
  end if;
end;
$postconditions$;

commit;
