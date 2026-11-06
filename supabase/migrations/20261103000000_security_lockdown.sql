-- Migration: 20261103000000_security_lockdown.sql
-- Description: Emergency security lockdown revoking unrestricted public/anon/authenticated
--              access to core application tables and functions while preserving existing
--              normal service-role backend operations without granting additional privileges.

begin;

-- ============================================================================
-- 1. Ensure Row Level Security (RLS) is enabled on all six application tables
-- ============================================================================
alter table public.houses enable row level security;
alter table public.house_details enable row level security;
alter table public.members enable row level security;
alter table public.approvals enable row level security;
alter table public.committee_members enable row level security;
alter table public.committee_member_phone_sync_operations enable row level security;

-- ============================================================================
-- 2. Drop all legacy permissive policies on application tables
-- ============================================================================
-- public.houses
drop policy if exists "Allow all" on public.houses;
drop policy if exists "Allow insert houses" on public.houses;
drop policy if exists "Allow public read houses" on public.houses;
drop policy if exists "Allow read houses" on public.houses;
drop policy if exists "Allow update own house" on public.houses;
drop policy if exists "allow insert houses" on public.houses;
drop policy if exists "allow select houses" on public.houses;

-- public.house_details
drop policy if exists "Allow all" on public.house_details;

-- public.members
drop policy if exists "Allow all" on public.members;
drop policy if exists "allow insert members" on public.members;
drop policy if exists "allow select members" on public.members;

-- public.approvals
drop policy if exists "allow all approvals" on public.approvals;

-- ============================================================================
-- 3. Revoke all table privileges from public, anon, and authenticated
-- ============================================================================
revoke all on table public.houses from public, anon, authenticated;
revoke all on table public.house_details from public, anon, authenticated;
revoke all on table public.members from public, anon, authenticated;
revoke all on table public.approvals from public, anon, authenticated;
revoke all on table public.committee_members from public, anon, authenticated;
revoke all on table public.committee_member_phone_sync_operations from public, anon, authenticated;

-- ============================================================================
-- 4. Revoke unnecessary TRUNCATE, REFERENCES, and TRIGGER from all roles
-- ============================================================================
revoke truncate, references, trigger on table public.houses from public, anon, authenticated, service_role;
revoke truncate, references, trigger on table public.house_details from public, anon, authenticated, service_role;
revoke truncate, references, trigger on table public.members from public, anon, authenticated, service_role;
revoke truncate, references, trigger on table public.approvals from public, anon, authenticated, service_role;
revoke truncate, references, trigger on table public.committee_members from public, anon, authenticated, service_role;
revoke truncate, references, trigger on table public.committee_member_phone_sync_operations from public, anon, authenticated, service_role;

-- ============================================================================
-- 5. Revoke execution of legacy unauthenticated PIN RPC login_user
-- ============================================================================
revoke all on function public.login_user(text, text) from public, anon, authenticated;

-- ============================================================================
-- 6. Verification Assertions using effective-permission checks (has_table_privilege)
--    The transaction will abort immediately if any security condition is violated.
-- ============================================================================
do $$
declare
  t text;
  p text;
  r text;
  v_bad_policies integer;
  v_rls_disabled integer;
  v_table_array text[] := array[
    'public.houses',
    'public.house_details',
    'public.members',
    'public.approvals',
    'public.committee_members',
    'public.committee_member_phone_sync_operations'
  ];
  v_client_roles text[] := array['anon', 'authenticated'];
  v_client_privs text[] := array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'];
  v_unwanted_sr_privs text[] := array['TRUNCATE', 'REFERENCES', 'TRIGGER'];
begin
  -- Assertion 1: anon and authenticated have NO privileges on any of the six tables
  foreach r in array v_client_roles loop
    foreach t in array v_table_array loop
      foreach p in array v_client_privs loop
        if has_table_privilege(r, t, p) then
          raise exception 'Security assertion failed: % still has % on %', r, p, t;
        end if;
      end loop;
    end loop;
  end loop;

  -- Assertion 2: service_role no longer has TRUNCATE, REFERENCES, or TRIGGER on the six tables
  foreach t in array v_table_array loop
    foreach p in array v_unwanted_sr_privs loop
      if has_table_privilege('service_role', t, p) then
        raise exception 'Security assertion failed: service_role still has % on %', p, t;
      end if;
    end loop;
  end loop;

  -- Assertion 3: Existing required service-role DML permissions remain intact without additions
  -- houses: SELECT, INSERT, UPDATE
  if not has_table_privilege('service_role', 'public.houses', 'SELECT') or
     not has_table_privilege('service_role', 'public.houses', 'INSERT') or
     not has_table_privilege('service_role', 'public.houses', 'UPDATE') then
    raise exception 'Security assertion failed: service_role lost required DML privilege on public.houses';
  end if;

  -- house_details: SELECT, INSERT, UPDATE
  if not has_table_privilege('service_role', 'public.house_details', 'SELECT') or
     not has_table_privilege('service_role', 'public.house_details', 'INSERT') or
     not has_table_privilege('service_role', 'public.house_details', 'UPDATE') then
    raise exception 'Security assertion failed: service_role lost required DML privilege on public.house_details';
  end if;

  -- members: SELECT, INSERT, UPDATE, DELETE
  if not has_table_privilege('service_role', 'public.members', 'SELECT') or
     not has_table_privilege('service_role', 'public.members', 'INSERT') or
     not has_table_privilege('service_role', 'public.members', 'UPDATE') or
     not has_table_privilege('service_role', 'public.members', 'DELETE') then
    raise exception 'Security assertion failed: service_role lost required DML privilege on public.members';
  end if;

  -- committee_members: SELECT, INSERT, UPDATE
  if not has_table_privilege('service_role', 'public.committee_members', 'SELECT') or
     not has_table_privilege('service_role', 'public.committee_members', 'INSERT') or
     not has_table_privilege('service_role', 'public.committee_members', 'UPDATE') then
    raise exception 'Security assertion failed: service_role lost required DML privilege on public.committee_members';
  end if;

  -- committee_member_phone_sync_operations: SELECT, INSERT, UPDATE, DELETE
  if not has_table_privilege('service_role', 'public.committee_member_phone_sync_operations', 'SELECT') or
     not has_table_privilege('service_role', 'public.committee_member_phone_sync_operations', 'INSERT') or
     not has_table_privilege('service_role', 'public.committee_member_phone_sync_operations', 'UPDATE') or
     not has_table_privilege('service_role', 'public.committee_member_phone_sync_operations', 'DELETE') then
    raise exception 'Security assertion failed: service_role lost required DML privilege on public.committee_member_phone_sync_operations';
  end if;

  -- Assertion 4: anon and authenticated cannot execute login_user(text, text)
  if has_function_privilege('anon', 'public.login_user(text, text)', 'EXECUTE') then
    raise exception 'Security assertion failed: anon can still execute public.login_user';
  end if;
  if has_function_privilege('authenticated', 'public.login_user(text, text)', 'EXECUTE') then
    raise exception 'Security assertion failed: authenticated can still execute public.login_user';
  end if;

  -- Assertion 5: Row Level Security remains enabled on all six tables
  select count(*)
  into v_rls_disabled
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public'
    and c.relname in (
      'houses',
      'house_details',
      'members',
      'approvals',
      'committee_members',
      'committee_member_phone_sync_operations'
    )
    and c.relrowsecurity = false;

  if v_rls_disabled > 0 then
    raise exception 'Security assertion failed: % tables have RLS disabled', v_rls_disabled;
  end if;

  -- Assertion 6: All identified legacy unrestricted policies are removed
  select count(*)
  into v_bad_policies
  from pg_policies
  where schemaname = 'public'
    and tablename in ('houses', 'house_details', 'members', 'approvals')
    and policyname in (
      'Allow all',
      'Allow insert houses',
      'Allow public read houses',
      'Allow read houses',
      'Allow update own house',
      'allow insert houses',
      'allow select houses',
      'allow insert members',
      'allow select members',
      'allow all approvals'
    );

  if v_bad_policies > 0 then
    raise exception 'Security assertion failed: % legacy policies remain on application tables', v_bad_policies;
  end if;
end;
$$;

commit;
