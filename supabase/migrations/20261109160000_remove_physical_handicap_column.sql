-- Migration: 20261109160000_remove_physical_handicap_column.sql
-- Description: Removes the physical handicap feature from public.members by dropping
--              both public.members.handicapped and the dormant public.members.is_handicapped column.
-- Dependencies: None. No views, triggers, check constraints, foreign keys or RPCs reference these columns.
-- Safety: Uses explicit ALTER TABLE ... DROP COLUMN without CASCADE.
-- Assertions: Verifies target columns are removed and all other member columns, table, and constraints are preserved.

begin;

-- 1. Drop active handicap column without CASCADE
alter table public.members
  drop column if exists handicapped;

-- 2. Drop dormant legacy column from initial schema without CASCADE
alter table public.members
  drop column if exists is_handicapped;

-- 3. Assertions block
do $$
declare
  v_col text;
begin
  -- Assertion 1: Neither handicap column exists on public.members
  if exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'members'
       and column_name in ('handicapped', 'is_handicapped')
  ) then
    raise exception 'Migration assertion failed: handicap column still exists on public.members';
  end if;

  -- Assertion 2: All required member columns remain fully preserved
  foreach v_col in array array[
    'id',
    'house_id',
    'full_name',
    'gender',
    'age',
    'relation',
    'marital_status',
    'education',
    'occupation',
    'madrasa_education',
    'disease',
    'remarks',
    'created_at'
  ] loop
    if not exists (
      select 1
        from information_schema.columns
       where table_schema = 'public'
         and table_name = 'members'
         and column_name = v_col
    ) then
      raise exception 'Migration assertion failed: required member column public.members(%) is missing', v_col;
    end if;
  end loop;

  -- Assertion 3: Table public.members exists and primary key constraint is intact
  if not exists (
    select 1
      from pg_constraint
     where conrelid = 'public.members'::regclass
       and conname = 'members_pkey'
       and contype = 'p'
  ) then
    raise exception 'Migration assertion failed: members_pkey constraint is missing';
  end if;

  -- Assertion 4: Foreign key constraint to houses table remains intact
  if not exists (
    select 1
      from pg_constraint
     where conrelid = 'public.members'::regclass
       and conname = 'members_house_id_fkey'
       and contype = 'f'
  ) then
    raise exception 'Migration assertion failed: members_house_id_fkey constraint is missing';
  end if;
end;
$$;

commit;
