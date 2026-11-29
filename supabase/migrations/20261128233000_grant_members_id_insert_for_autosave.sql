-- ============================================================================
-- Migration: 20261128233000_grant_members_id_insert_for_autosave.sql
-- Description: Stage 3 Family Member Autosave permission prerequisite.
--              Grants narrow column-level INSERT privilege on public.members(id)
--              to authenticated residents so client-generated stable UUIDs can
--              guarantee idempotent draft creation and retry recovery without
--              duplicate rows.
--
-- Security & Preservation:
-- - Grants ONLY INSERT (id) on public.members to authenticated.
-- - Does NOT grant UPDATE on id, does NOT grant INSERT/UPDATE on created_at,
--   updated_at, or row_version, and does NOT grant broad table-level INSERT/UPDATE.
-- - Preserves all existing members RLS policies, triggers, and service_role grants.
-- ============================================================================

begin;

grant insert (id) on table public.members to authenticated;

do $$
declare
  v_policy text;
begin
  -- Assertion 1: authenticated has narrow INSERT privilege on public.members(id)
  if not has_column_privilege('authenticated', 'public.members', 'id', 'INSERT') then
    raise exception 'Migration assertion failed: authenticated lacks INSERT on public.members(id)';
  end if;

  -- Assertion 2: authenticated still cannot UPDATE id or write server-managed metadata columns
  if has_column_privilege('authenticated', 'public.members', 'id', 'UPDATE') or
     has_column_privilege('authenticated', 'public.members', 'created_at', 'INSERT') or
     has_column_privilege('authenticated', 'public.members', 'created_at', 'UPDATE') or
     has_column_privilege('authenticated', 'public.members', 'updated_at', 'INSERT') or
     has_column_privilege('authenticated', 'public.members', 'updated_at', 'UPDATE') or
     has_column_privilege('authenticated', 'public.members', 'row_version', 'INSERT') or
     has_column_privilege('authenticated', 'public.members', 'row_version', 'UPDATE') then
    raise exception 'Migration assertion failed: excessive write privileges on protected public.members columns';
  end if;

  -- Assertion 3: No broad table-level INSERT or UPDATE grant on public.members for authenticated/anon
  if exists (
    select 1
      from information_schema.table_privileges
     where table_schema = 'public'
       and table_name = 'members'
       and grantee in ('public', 'anon', 'authenticated')
       and privilege_type in ('INSERT', 'UPDATE')
  ) then
    raise exception 'Migration assertion failed: broad table-level INSERT/UPDATE privilege detected on public.members';
  end if;

  -- Assertion 4: anon still has zero privileges on public.members and RLS stays enabled
  if has_table_privilege('anon', 'public.members', 'SELECT') or
     has_table_privilege('anon', 'public.members', 'INSERT') or
     has_table_privilege('anon', 'public.members', 'UPDATE') or
     has_table_privilege('anon', 'public.members', 'DELETE') then
    raise exception 'Migration assertion failed: anon has privileges on public.members';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.members'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Migration assertion failed: RLS not enabled on public.members';
  end if;

  -- Assertion 5: Existing owner-based RLS policies on public.members remain intact
  foreach v_policy in array array[
    'members_owner_select',
    'members_owner_insert',
    'members_owner_update',
    'members_owner_delete'
  ] loop
    if not exists (
      select 1
        from pg_catalog.pg_policy
       where polrelid = 'public.members'::regclass
         and polname = v_policy
    ) then
      raise exception 'Migration assertion failed: RLS policy % missing on public.members', v_policy;
    end if;
  end loop;
end $$;

commit;
