-- ============================================================================
-- Migration: 20261128162000_add_member_additional_information.sql
-- Description: Adds three optional Additional Information columns to
--              public.members (is_orphan_under_18, blood_group,
--              interested_in_blood_donation), validates blood_group values,
--              grants minimal column-level INSERT/UPDATE privileges to
--              authenticated residents, and preserves all existing records.
--
-- Semantics:
--   is_orphan_under_18:           true = Yes, false = No, null = Not answered
--   blood_group:                  A+, A-, B+, B-, AB+, AB-, O+, O-, or null
--   interested_in_blood_donation: true = Yes, false = No, null = Not answered
--
-- Data Preservation & Security:
-- - Does NOT backfill existing rows; all existing records stay NULL.
-- - Does NOT modify existing RLS policies, SELECT, or unrelated columns.
-- ============================================================================

begin;

-- 1. Add nullable Additional Information columns on public.members
alter table public.members
  add column if not exists is_orphan_under_18 boolean null,
  add column if not exists blood_group text null,
  add column if not exists interested_in_blood_donation boolean null;

-- 2. Enforce allowed Blood Group values (or NULL)
alter table public.members
  drop constraint if exists members_blood_group_valid;

alter table public.members
  add constraint members_blood_group_valid
  check (
    blood_group is null
    or blood_group in ('A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-')
  );

-- 3. Grant minimal column-level INSERT/UPDATE privileges to authenticated residents
grant insert (
  is_orphan_under_18,
  blood_group,
  interested_in_blood_donation
) on table public.members to authenticated;

grant update (
  is_orphan_under_18,
  blood_group,
  interested_in_blood_donation
) on table public.members to authenticated;

-- 4. Verification Assertions
do $$
declare
  v_col text;
  v_bool_cols text[] := array[
    'is_orphan_under_18',
    'interested_in_blood_donation'
  ];
  v_all_new_cols text[] := array[
    'is_orphan_under_18',
    'blood_group',
    'interested_in_blood_donation'
  ];
  v_preserved_cols text[] := array[
    'is_bedridden',
    'has_cancer',
    'has_kidney_disease',
    'has_serious_illness',
    'has_disability_over_40_percent',
    'has_other_health_condition',
    'other_health_condition_details',
    'disease',
    'date_of_birth'
  ];
begin
  -- Assertion 1: Boolean columns exist as nullable boolean with no default
  foreach v_col in array v_bool_cols loop
    if not exists (
      select 1
        from information_schema.columns
       where table_schema = 'public'
         and table_name = 'members'
         and column_name = v_col
         and data_type = 'boolean'
         and is_nullable = 'YES'
         and column_default is null
    ) then
      raise exception 'Migration assertion failed: public.members(%) missing or incorrect boolean definition', v_col;
    end if;
  end loop;

  -- Assertion 2: blood_group exists as nullable text with no default
  if not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'members'
       and column_name = 'blood_group'
       and data_type = 'text'
       and is_nullable = 'YES'
       and column_default is null
  ) then
    raise exception 'Migration assertion failed: public.members(blood_group) missing or incorrect text definition';
  end if;

  -- Assertion 3: Blood group check constraint exists
  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.members'::regclass
       and conname = 'members_blood_group_valid'
       and contype = 'c'
  ) then
    raise exception 'Migration assertion failed: constraint members_blood_group_valid missing on public.members';
  end if;

  -- Assertion 4: Existing structured health, legacy disease, and DOB columns remain intact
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
