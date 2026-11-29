-- ============================================================================
-- Migration: 20261128155000_add_disability_over_40_percent.sql
-- Description: Adds the sixth structured tri-state health condition column
--              (has_disability_over_40_percent) to public.members, grants
--              minimal column-level INSERT/UPDATE privileges to authenticated
--              residents, and preserves all existing records and legacy data.
--
-- Semantics for has_disability_over_40_percent:
--   true  = Yes
--   false = No
--   null  = Not answered (default NULL; existing rows stay NULL)
-- ============================================================================

begin;

-- 1. Add nullable boolean column on public.members (default NULL)
alter table public.members
  add column if not exists has_disability_over_40_percent boolean null;

-- 2. Grant minimal column-level INSERT/UPDATE privileges to authenticated residents
grant insert (has_disability_over_40_percent) on table public.members to authenticated;
grant update (has_disability_over_40_percent) on table public.members to authenticated;

-- 3. Verification Assertions
do $$
declare
  v_col text;
  v_preserved_cols text[] := array[
    'is_bedridden',
    'has_cancer',
    'has_kidney_disease',
    'has_serious_illness',
    'has_other_health_condition',
    'other_health_condition_details',
    'disease'
  ];
begin
  -- Assertion 1: has_disability_over_40_percent exists as nullable boolean with no default
  if not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'members'
       and column_name = 'has_disability_over_40_percent'
       and data_type = 'boolean'
       and is_nullable = 'YES'
       and column_default is null
  ) then
    raise exception 'Migration assertion failed: public.members(has_disability_over_40_percent) missing or incorrect';
  end if;

  -- Assertion 2: Existing structured health columns and legacy disease column remain intact
  foreach v_col in array v_preserved_cols loop
    if not exists (
      select 1
        from information_schema.columns
       where table_schema = 'public'
         and table_name = 'members'
         and column_name = v_col
    ) then
      raise exception 'Migration assertion failed: existing column public.members(%) missing', v_col;
    end if;
  end loop;

  -- Assertion 3: Column-level INSERT/UPDATE privileges granted for authenticated on new column
  if not has_column_privilege('authenticated', 'public.members', 'has_disability_over_40_percent', 'INSERT') or
     not has_column_privilege('authenticated', 'public.members', 'has_disability_over_40_percent', 'UPDATE') then
    raise exception 'Migration assertion failed: authenticated lacks INSERT/UPDATE on public.members(has_disability_over_40_percent)';
  end if;

  -- Assertion 4: Generated columns remain protected and anon has no privileges on public.members
  if has_column_privilege('authenticated', 'public.members', 'id', 'INSERT') or
     has_column_privilege('authenticated', 'public.members', 'id', 'UPDATE') or
     has_column_privilege('authenticated', 'public.members', 'created_at', 'INSERT') or
     has_column_privilege('authenticated', 'public.members', 'created_at', 'UPDATE') or
     has_table_privilege('anon', 'public.members', 'SELECT') or
     has_table_privilege('anon', 'public.members', 'INSERT') or
     has_table_privilege('anon', 'public.members', 'UPDATE') or
     has_table_privilege('anon', 'public.members', 'DELETE') then
    raise exception 'Migration assertion failed: excessive privileges detected on public.members';
  end if;

  -- Assertion 5: RLS remains enabled on public.members
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.members'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Migration assertion failed: RLS is not enabled on public.members';
  end if;
end $$;

commit;
