-- Migration: 20261110000000_add_member_date_of_birth.sql
-- Description: Adds nullable date_of_birth column to public.members, grants minimal
--              column privileges to authenticated residents, and installs an automatic
--              age synchronization trigger respecting Asia/Kolkata timezone.

begin;

-- 1. Add date_of_birth column (nullable DATE)
alter table public.members
  add column if not exists date_of_birth date null;

-- 2. Grant minimal column-level privileges to authenticated residents
grant insert (date_of_birth) on table public.members to authenticated;
grant update (date_of_birth) on table public.members to authenticated;

-- 3. Create or replace age synchronization trigger function
create or replace function public.sync_member_age_from_dob()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date;
begin
  -- Resolve current date in Mahall timezone (Asia/Kolkata)
  v_today := (timezone('Asia/Kolkata', now()))::date;

  if new.date_of_birth is not null then
    -- Reject future date of birth
    if new.date_of_birth > v_today then
      raise exception 'Date of birth cannot be in the future';
    end if;

    -- Calculate exact age based on Gregorian calendar (including leap years)
    new.age := date_part('year', age(v_today, new.date_of_birth))::integer;
  end if;

  -- Validate age range if age is present (either calculated or manually entered)
  if new.age is not null and (new.age < 0 or new.age > 130) then
    raise exception 'Age must be a whole number from 0 to 130';
  end if;

  return new;
end;
$$;

-- 4. Install BEFORE INSERT OR UPDATE trigger on public.members
drop trigger if exists trg_sync_member_age_from_dob on public.members;
create trigger trg_sync_member_age_from_dob
  before insert or update on public.members
  for each row
  execute function public.sync_member_age_from_dob();

-- 5. Assertions block
do $$
declare
  v_col text;
begin
  -- Assertion 1: date_of_birth column exists with type 'date' and is nullable
  if not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'members'
       and column_name = 'date_of_birth'
       and data_type = 'date'
       and is_nullable = 'YES'
  ) then
    raise exception 'Migration assertion failed: date_of_birth column missing or incorrect type';
  end if;

  -- Assertion 2: All existing member columns remain intact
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
      raise exception 'Migration assertion failed: required column % is missing', v_col;
    end if;
  end loop;

  -- Assertion 3: Column privileges granted on date_of_birth for authenticated
  if not has_column_privilege('authenticated', 'public.members', 'date_of_birth', 'INSERT') or
     not has_column_privilege('authenticated', 'public.members', 'date_of_birth', 'UPDATE') then
    raise exception 'Migration assertion failed: authenticated lacks required column privilege on public.members(date_of_birth)';
  end if;

  -- Assertion 4: Trigger trg_sync_member_age_from_dob exists
  if not exists (
    select 1
      from pg_trigger
     where tgname = 'trg_sync_member_age_from_dob'
       and tgrelid = 'public.members'::regclass
  ) then
    raise exception 'Migration assertion failed: trg_sync_member_age_from_dob trigger missing';
  end if;
end $$;

commit;
