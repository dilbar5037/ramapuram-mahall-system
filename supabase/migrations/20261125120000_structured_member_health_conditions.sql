-- ============================================================================
-- Migration: 20261125120000_structured_member_health_conditions.sql
-- Description: Adds structured tri-state health condition columns to
--              public.members (nullable booleans + nullable details text),
--              grants minimal column-level INSERT/UPDATE privileges to
--              authenticated residents, and preserves legacy disease notes.
--
-- Semantics for boolean columns:
--   true  = Yes
--   false = No
--   null  = Not answered
-- "None of these" is represented by setting all five booleans to false.
--
-- Data Preservation & Security:
-- - Does NOT rename, drop, or backfill existing public.members.disease values.
-- - Does NOT alter existing RLS policies or grant broad table privileges.
-- ============================================================================

begin;

-- 1. Add nullable structured health condition columns on public.members
alter table public.members
  add column if not exists is_bedridden boolean null,
  add column if not exists has_cancer boolean null,
  add column if not exists has_kidney_disease boolean null,
  add column if not exists has_serious_illness boolean null,
  add column if not exists has_other_health_condition boolean null,
  add column if not exists other_health_condition_details text null;

-- 2. Enforce that "Other health condition = Yes" requires non-empty details
alter table public.members
  drop constraint if exists members_other_health_details_required;

alter table public.members
  add constraint members_other_health_details_required
  check (
    has_other_health_condition is not true
    or pg_catalog.length(pg_catalog.btrim(coalesce(other_health_condition_details, ''))) > 0
  );

-- 3. Grant minimal column-level INSERT/UPDATE privileges to authenticated residents
-- (SELECT and DELETE are already controlled by owner-based RLS on public.members)
grant insert (
  is_bedridden,
  has_cancer,
  has_kidney_disease,
  has_serious_illness,
  has_other_health_condition,
  other_health_condition_details
) on table public.members to authenticated;

grant update (
  is_bedridden,
  has_cancer,
  has_kidney_disease,
  has_serious_illness,
  has_other_health_condition,
  other_health_condition_details
) on table public.members to authenticated;

-- 4. Verification Assertions
do $$
declare
  v_col text;
  v_bool_cols text[] := array[
    'is_bedridden',
    'has_cancer',
    'has_kidney_disease',
    'has_serious_illness',
    'has_other_health_condition'
  ];
  v_all_new_cols text[] := array[
    'is_bedridden',
    'has_cancer',
    'has_kidney_disease',
    'has_serious_illness',
    'has_other_health_condition',
    'other_health_condition_details'
  ];
  v_preserved_cols text[] := array[
    'id',
    'house_id',
    'full_name',
    'gender',
    'age',
    'date_of_birth',
    'relation',
    'marital_status',
    'education',
    'occupation',
    'madrasa_education',
    'disease',
    'remarks',
    'created_at'
  ];
begin
  -- Assertion 1: All 5 boolean health columns exist, are boolean, and are nullable
  foreach v_col in array v_bool_cols loop
    if not exists (
      select 1
        from information_schema.columns
       where table_schema = 'public'
         and table_name = 'members'
         and column_name = v_col
         and data_type = 'boolean'
         and is_nullable = 'YES'
    ) then
      raise exception 'Migration assertion failed: boolean column public.members(%) missing or incorrect', v_col;
    end if;
  end loop;

  -- Assertion 2: other_health_condition_details exists as nullable text
  if not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'members'
       and column_name = 'other_health_condition_details'
       and data_type = 'text'
       and is_nullable = 'YES'
  ) then
    raise exception 'Migration assertion failed: public.members(other_health_condition_details) missing or incorrect';
  end if;

  -- Assertion 3: All existing member columns (including legacy disease and date_of_birth) remain intact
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

  -- Assertion 4: Check constraint members_other_health_details_required exists
  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.members'::regclass
       and conname = 'members_other_health_details_required'
       and contype = 'c'
  ) then
    raise exception 'Migration assertion failed: members_other_health_details_required constraint missing';
  end if;

  -- Assertion 5: Column-level INSERT/UPDATE privileges granted for authenticated on new columns
  foreach v_col in array v_all_new_cols loop
    if not has_column_privilege('authenticated', 'public.members', v_col, 'INSERT') or
       not has_column_privilege('authenticated', 'public.members', v_col, 'UPDATE') then
      raise exception 'Migration assertion failed: authenticated lacks INSERT/UPDATE on public.members(%)', v_col;
    end if;
  end loop;

  -- Assertion 6: Generated columns remain protected and anon has no privileges on public.members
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

  -- Assertion 7: RLS remains enabled on public.members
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
