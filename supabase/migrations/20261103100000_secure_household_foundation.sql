-- Migration: 20261103100000_secure_household_foundation.sql
-- Description: Additive database foundation for authenticated household architecture
--              reconciled into a single central public.houses table.
--              Modifies public.houses (phone_number DROP NOT NULL, pin DROP NOT NULL,
--              status CHECK constraint supporting 'unclaimed', 'pending', 'approved',
--              'rejected', 'archived', adds is_committee_managed, claimed_at,
--              mahall_ward_number, and locality).
--              Creates public.household_users, establishes security-definer helper
--              functions with exact module resolution, grants least-privilege
--              column-level permissions, enforces ward/locality data integrity,
--              and applies strict owner-based Row Level Security policies.

begin;

-- ============================================================================
-- 1. Adjust public.houses schema for single-table architecture
-- ============================================================================

-- Make phone_number nullable for unclaimed official houses (PostgreSQL UNIQUE permits multiple NULLs)
alter table public.houses
  alter column phone_number drop not null;

-- Make legacy pin nullable (passwords managed in auth.users)
alter table public.houses
  alter column pin drop not null;

-- Add committee management and claim tracking columns
alter table public.houses
  add column if not exists is_committee_managed boolean not null default false,
  add column if not exists claimed_at timestamptz null,
  add column if not exists mahall_ward_number text null,
  add column if not exists locality text null;

-- Replace status check constraint with exhaustive lifecycle enum
alter table public.houses
  drop constraint if exists houses_status_check;

alter table public.houses
  add constraint houses_status_check
  check (status in ('unclaimed', 'pending', 'approved', 'rejected', 'archived'));

-- Set default status for newly provisioned official houses
alter table public.houses
  alter column status set default 'unclaimed';

-- Indexes for performance on status and lookups
create index if not exists idx_houses_status_active
  on public.houses (status)
  where status != 'archived';

create index if not exists idx_houses_mahall_number_status
  on public.houses (mahall_house_number, status);

-- ============================================================================
-- 2. Create public.household_users mapping table
-- ============================================================================
create table if not exists public.household_users (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users (id) on delete cascade,
  house_id uuid not null unique references public.houses (id) on delete cascade,
  created_at timestamptz not null default now()
);

-- Enable Row Level Security immediately
alter table public.household_users enable row level security;

-- Strictly deny public, anon, and authenticated from direct table access
revoke all on table public.household_users from public, anon, authenticated;

-- Grant required DML privileges to service_role only for trusted backend operations
grant select, insert, update, delete on table public.household_users to service_role;
revoke truncate, references, trigger on table public.household_users from service_role;

-- ============================================================================
-- 3. Security-definer helper: get_authenticated_household_id()
-- ============================================================================
create or replace function public.get_authenticated_household_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select hu.house_id
  from public.household_users as hu
  where hu.user_id = auth.uid()
  limit 1;
$$;

revoke all on function public.get_authenticated_household_id() from public, anon;
grant execute on function public.get_authenticated_household_id() to authenticated;

-- ============================================================================
-- 4. Security-definer helper: get_my_authorized_modules()
--    Resolves exact role modules:
--    - Admin -> 'admin' only (not automatically assigned 'committee')
--    - Committee Member -> 'committee' only (uses production role 'committee')
--    - Household User -> 'household' only (for pending, approved, or rejected claims)
--    - Dual links (e.g. Committee + Household, Admin + Household) receive both
--    - Inactive staff receive only their household module (if linked)
-- ============================================================================
create or replace function public.get_my_authorized_modules()
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_modules text[] := array[]::text[];
  v_staff_role text;
  v_staff_active boolean;
  v_has_household boolean;
begin
  if v_uid is null then
    return v_modules;
  end if;

  -- 1. Resolve staff role from public.committee_members (active staff only)
  select cm.role, cm.is_active
    into v_staff_role, v_staff_active
    from public.committee_members as cm
   where cm.user_id = v_uid
   limit 1;

  if v_staff_role is not null and v_staff_active = true then
    if v_staff_role = 'admin' then
      v_modules := array_append(v_modules, 'admin');
    elsif v_staff_role = 'committee' then
      v_modules := array_append(v_modules, 'committee');
    end if;
  end if;

  -- 2. Resolve household membership from public.household_users join public.houses
  -- Mapped households in pending, approved, or rejected state retain household access
  select exists (
    select 1
      from public.household_users as hu
      join public.houses as h
        on h.id = hu.house_id
     where hu.user_id = v_uid
       and h.status in ('pending', 'approved', 'rejected')
  ) into v_has_household;

  if v_has_household then
    v_modules := array_append(v_modules, 'household');
  end if;

  return v_modules;
end;
$$;

revoke all on function public.get_my_authorized_modules() from public, anon;
grant execute on function public.get_my_authorized_modules() to authenticated;

-- ============================================================================
-- 5. Least-privilege column and table permissions for authenticated role
-- ============================================================================

-- --- public.houses ---
-- SELECT only necessary columns on houses (id, mahall_house_number, status, mahall_ward_number, locality)
grant select (
  id,
  mahall_house_number,
  status,
  mahall_ward_number,
  locality
) on table public.houses to authenticated;

-- UPDATE only status and is_approved columns (required for _submitData workflow)
grant update (status, is_approved) on table public.houses to authenticated;

-- --- public.house_details ---
-- SELECT own household details
grant select on table public.house_details to authenticated;
-- Column-level INSERT: fields populated by house_details_page.dart (excludes id, created_at)
grant insert (
  house_id,
  mahall_house_number,
  head_name,
  father_name,
  father_alive,
  house_name,
  mahall_ward_number,
  locality,
  phone_number,
  whatsapp_number,
  ration_card_no,
  house_type,
  ration_card_type
) on table public.house_details to authenticated;
-- Column-level UPDATE: fields updated by house_details_page.dart (excludes id, created_at)
grant update (
  house_id,
  mahall_house_number,
  head_name,
  father_name,
  father_alive,
  house_name,
  mahall_ward_number,
  locality,
  phone_number,
  whatsapp_number,
  ration_card_no,
  house_type,
  ration_card_type
) on table public.house_details to authenticated;

-- --- public.members ---
-- SELECT own household family members
grant select on table public.members to authenticated;
-- DELETE own household family members
grant delete on table public.members to authenticated;
-- Column-level INSERT: fields populated by member_form_page.dart (excludes id, created_at)
grant insert (
  house_id,
  full_name,
  gender,
  age,
  relation,
  marital_status,
  education,
  occupation,
  madrasa_education,
  disease,
  handicapped,
  remarks
) on table public.members to authenticated;
-- Column-level UPDATE: fields updated by member_form_page.dart (excludes id, created_at)
grant update (
  house_id,
  full_name,
  gender,
  age,
  relation,
  marital_status,
  education,
  occupation,
  madrasa_education,
  disease,
  handicapped,
  remarks
) on table public.members to authenticated;

-- ============================================================================
-- 6. Ward, Locality, and House Number Data Integrity
-- ============================================================================
create or replace function public.enforce_house_details_integrity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_house record;
begin
  select id, mahall_house_number, mahall_ward_number, locality
    into v_house
    from public.houses
   where id = new.house_id;

  if not found then
    raise exception 'Referenced house does not exist: %', new.house_id;
  end if;

  -- Enforce exact matching mahall_house_number
  new.mahall_house_number := v_house.mahall_house_number;

  -- Enforce matching ward if official house has ward assigned
  if v_house.mahall_ward_number is not null then
    if new.mahall_ward_number is not null and new.mahall_ward_number <> v_house.mahall_ward_number then
      raise exception 'Submitted ward (%) does not match official house ward (%)',
        new.mahall_ward_number, v_house.mahall_ward_number;
    end if;
    new.mahall_ward_number := v_house.mahall_ward_number;
  elsif new.mahall_ward_number is not null then
    -- Sync ward to house master row if not yet set
    update public.houses
       set mahall_ward_number = new.mahall_ward_number
     where id = v_house.id;
  end if;

  -- Enforce matching locality if official house has locality assigned
  if v_house.locality is not null then
    if new.locality is not null and new.locality <> v_house.locality then
      raise exception 'Submitted locality (%) does not match official house locality (%)',
        new.locality, v_house.locality;
    end if;
    new.locality := v_house.locality;
  elsif new.locality is not null then
    -- Sync locality to house master row if not yet set
    update public.houses
       set locality = new.locality
     where id = v_house.id;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_enforce_house_details_integrity on public.house_details;
create trigger trg_enforce_house_details_integrity
  before insert or update on public.house_details
  for each row
  execute function public.enforce_house_details_integrity();

-- ============================================================================
-- 7. Owner-based Row Level Security policies
-- ============================================================================

-- --- public.houses ---
drop policy if exists "houses_owner_select" on public.houses;
create policy "houses_owner_select"
  on public.houses
  as permissive
  for select
  to authenticated
  using (
    id = public.get_authenticated_household_id()
  );

drop policy if exists "houses_owner_update_status" on public.houses;
create policy "houses_owner_update_status"
  on public.houses
  as permissive
  for update
  to authenticated
  using (
    id = public.get_authenticated_household_id()
    and is_approved = false
  )
  with check (
    id = public.get_authenticated_household_id()
    and is_approved = false
    and status = 'pending'
  );

-- --- public.house_details ---
drop policy if exists "house_details_owner_select" on public.house_details;
create policy "house_details_owner_select"
  on public.house_details
  as permissive
  for select
  to authenticated
  using (
    house_id = public.get_authenticated_household_id()
  );

drop policy if exists "house_details_owner_insert" on public.house_details;
create policy "house_details_owner_insert"
  on public.house_details
  as permissive
  for insert
  to authenticated
  with check (
    house_id = public.get_authenticated_household_id()
    and mahall_house_number = (
      select h.mahall_house_number
      from public.houses as h
      where h.id = public.get_authenticated_household_id()
    )
  );

drop policy if exists "house_details_owner_update" on public.house_details;
create policy "house_details_owner_update"
  on public.house_details
  as permissive
  for update
  to authenticated
  using (
    house_id = public.get_authenticated_household_id()
  )
  with check (
    house_id = public.get_authenticated_household_id()
    and mahall_house_number = (
      select h.mahall_house_number
      from public.houses as h
      where h.id = public.get_authenticated_household_id()
    )
  );

-- --- public.members ---
drop policy if exists "members_owner_select" on public.members;
create policy "members_owner_select"
  on public.members
  as permissive
  for select
  to authenticated
  using (
    house_id = public.get_authenticated_household_id()
  );

drop policy if exists "members_owner_insert" on public.members;
create policy "members_owner_insert"
  on public.members
  as permissive
  for insert
  to authenticated
  with check (
    house_id = public.get_authenticated_household_id()
  );

drop policy if exists "members_owner_update" on public.members;
create policy "members_owner_update"
  on public.members
  as permissive
  for update
  to authenticated
  using (
    house_id = public.get_authenticated_household_id()
  )
  with check (
    house_id = public.get_authenticated_household_id()
  );

drop policy if exists "members_owner_delete" on public.members;
create policy "members_owner_delete"
  on public.members
  as permissive
  for delete
  to authenticated
  using (
    house_id = public.get_authenticated_household_id()
  );

-- ============================================================================
-- 8. Verification Assertions
-- ============================================================================
do $$
declare
  v_col_nullable boolean;
  v_rls_enabled boolean;
  v_user_id_uq boolean;
  v_house_id_uq boolean;
  v_col text;
begin
  -- Assertion 1: public.houses.pin and phone_number are nullable
  select not attnotnull
    into v_col_nullable
    from pg_catalog.pg_attribute
   where attrelid = 'public.houses'::regclass
     and attname = 'pin'
     and attnum > 0
     and not attisdropped;

  if v_col_nullable is not true then
    raise exception 'Security assertion failed: public.houses.pin is not nullable';
  end if;

  select not attnotnull
    into v_col_nullable
    from pg_catalog.pg_attribute
   where attrelid = 'public.houses'::regclass
     and attname = 'phone_number'
     and attnum > 0
     and not attisdropped;

  if v_col_nullable is not true then
    raise exception 'Security assertion failed: public.houses.phone_number is not nullable';
  end if;

  -- Assertion 2: public.household_users exists and has RLS enabled
  select relrowsecurity
    into v_rls_enabled
    from pg_catalog.pg_class
   where oid = 'public.household_users'::regclass;

  if v_rls_enabled is not true then
    raise exception 'Security assertion failed: RLS is not enabled on public.household_users';
  end if;

  -- Assertion 3: unique constraint on household_users(user_id)
  select exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.household_users'::regclass
       and contype = 'u'
       and conkey = array[(
         select attnum from pg_catalog.pg_attribute
          where attrelid = 'public.household_users'::regclass
            and attname = 'user_id'
       )]
  ) into v_user_id_uq;

  if v_user_id_uq is not true then
    raise exception 'Security assertion failed: unique constraint on household_users(user_id) missing';
  end if;

  -- Assertion 4: unique constraint on household_users(house_id)
  select exists (
    select 1
      from pg_catalog.pg_constraint
     where conrelid = 'public.household_users'::regclass
       and contype = 'u'
       and conkey = array[(
         select attnum from pg_catalog.pg_attribute
          where attrelid = 'public.household_users'::regclass
            and attname = 'house_id'
       )]
  ) into v_house_id_uq;

  if v_house_id_uq is not true then
    raise exception 'Security assertion failed: unique constraint on household_users(house_id) missing';
  end if;

  -- Assertion 5: household_users has no table privileges for anon or authenticated
  if has_table_privilege('anon', 'public.household_users', 'SELECT') or
     has_table_privilege('anon', 'public.household_users', 'INSERT') or
     has_table_privilege('anon', 'public.household_users', 'UPDATE') or
     has_table_privilege('anon', 'public.household_users', 'DELETE') or
     has_table_privilege('authenticated', 'public.household_users', 'SELECT') or
     has_table_privilege('authenticated', 'public.household_users', 'INSERT') or
     has_table_privilege('authenticated', 'public.household_users', 'UPDATE') or
     has_table_privilege('authenticated', 'public.household_users', 'DELETE') then
    raise exception 'Security assertion failed: anon or authenticated has direct table privileges on public.household_users';
  end if;

  -- Assertion 6: service_role has required DML on household_users
  if not has_table_privilege('service_role', 'public.household_users', 'SELECT') or
     not has_table_privilege('service_role', 'public.household_users', 'INSERT') or
     not has_table_privilege('service_role', 'public.household_users', 'UPDATE') or
     not has_table_privilege('service_role', 'public.household_users', 'DELETE') then
    raise exception 'Security assertion failed: service_role lacks required DML privileges on public.household_users';
  end if;

  -- Assertion 7: helper functions execution privileges and null-safety
  if has_function_privilege('anon', 'public.get_authenticated_household_id()', 'EXECUTE') or
     not has_function_privilege('authenticated', 'public.get_authenticated_household_id()', 'EXECUTE') then
    raise exception 'Security assertion failed: execution permissions on public.get_authenticated_household_id() incorrect';
  end if;

  if exists (
    select 1
      from pg_catalog.pg_proc as p
      cross join lateral pg_catalog.aclexplode(
        coalesce(
          p.proacl,
          pg_catalog.acldefault('f', p.proowner)
        )
      ) as acl
     where p.oid = 'public.get_authenticated_household_id()'::regprocedure
       and acl.grantee = 0
       and acl.privilege_type = 'EXECUTE'
  ) then
    raise exception 'PUBLIC must not have EXECUTE permission on get_authenticated_household_id';
  end if;

  if has_function_privilege('anon', 'public.get_my_authorized_modules()', 'EXECUTE') or
     not has_function_privilege('authenticated', 'public.get_my_authorized_modules()', 'EXECUTE') then
    raise exception 'Security assertion failed: execution permissions on public.get_my_authorized_modules() incorrect';
  end if;

  if exists (
    select 1
      from pg_catalog.pg_proc as p
      cross join lateral pg_catalog.aclexplode(
        coalesce(
          p.proacl,
          pg_catalog.acldefault('f', p.proowner)
        )
      ) as acl
     where p.oid = 'public.get_my_authorized_modules()'::regprocedure
       and acl.grantee = 0
       and acl.privilege_type = 'EXECUTE'
  ) then
    raise exception 'PUBLIC must not have EXECUTE permission on get_my_authorized_modules';
  end if;

  if public.get_authenticated_household_id() is not null then
    raise exception 'Security assertion failed: get_authenticated_household_id() should return null when auth.uid() is null';
  end if;

  if public.get_my_authorized_modules() <> array[]::text[] then
    raise exception 'Security assertion failed: get_my_authorized_modules() should return empty array when auth.uid() is null';
  end if;

  -- Assertion 8: column-level privileges on public.houses
  if has_table_privilege('authenticated', 'public.houses', 'SELECT') then
    raise exception 'Security assertion failed: authenticated has broad table-level SELECT on public.houses';
  end if;

  if not has_column_privilege('authenticated', 'public.houses', 'id', 'SELECT') or
     not has_column_privilege('authenticated', 'public.houses', 'mahall_house_number', 'SELECT') or
     not has_column_privilege('authenticated', 'public.houses', 'status', 'SELECT') or
     not has_column_privilege('authenticated', 'public.houses', 'mahall_ward_number', 'SELECT') or
     not has_column_privilege('authenticated', 'public.houses', 'locality', 'SELECT') then
    raise exception 'Security assertion failed: authenticated lacks required column SELECT privilege on public.houses';
  end if;

  if has_column_privilege('authenticated', 'public.houses', 'pin', 'SELECT') or
     has_column_privilege('authenticated', 'public.houses', 'phone_number', 'SELECT') or
     has_column_privilege('authenticated', 'public.houses', 'is_approved', 'SELECT') or
     has_column_privilege('authenticated', 'public.houses', 'created_at', 'SELECT') or
     has_column_privilege('authenticated', 'public.houses', 'is_committee_managed', 'SELECT') or
     has_column_privilege('authenticated', 'public.houses', 'claimed_at', 'SELECT') then
    raise exception 'Security assertion failed: authenticated has excessive column SELECT privileges on public.houses';
  end if;

  if not has_column_privilege('authenticated', 'public.houses', 'status', 'UPDATE') or
     not has_column_privilege('authenticated', 'public.houses', 'is_approved', 'UPDATE') then
    raise exception 'Security assertion failed: authenticated lacks UPDATE on status/is_approved columns of public.houses';
  end if;

  if has_column_privilege('authenticated', 'public.houses', 'mahall_house_number', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'phone_number', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'pin', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'id', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'created_at', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'is_committee_managed', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'claimed_at', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'mahall_ward_number', 'UPDATE') or
     has_column_privilege('authenticated', 'public.houses', 'locality', 'UPDATE') or
     has_table_privilege('authenticated', 'public.houses', 'INSERT') or
     has_table_privilege('authenticated', 'public.houses', 'DELETE') then
    raise exception 'Security assertion failed: authenticated has excessive write privileges on public.houses';
  end if;

  -- Assertion 9: column-level privileges on public.house_details
  if not has_table_privilege('authenticated', 'public.house_details', 'SELECT') then
    raise exception 'Security assertion failed: authenticated lacks SELECT on public.house_details';
  end if;

  if has_table_privilege('authenticated', 'public.house_details', 'DELETE') then
    raise exception 'Security assertion failed: authenticated has DELETE on public.house_details';
  end if;

  if has_column_privilege('authenticated', 'public.house_details', 'id', 'INSERT') or
     has_column_privilege('authenticated', 'public.house_details', 'id', 'UPDATE') or
     has_column_privilege('authenticated', 'public.house_details', 'created_at', 'INSERT') or
     has_column_privilege('authenticated', 'public.house_details', 'created_at', 'UPDATE') then
    raise exception 'Security assertion failed: authenticated has excessive write privileges on house_details generated columns';
  end if;

  foreach v_col in array array[
    'house_id', 'mahall_house_number', 'head_name', 'father_name', 'father_alive',
    'house_name', 'mahall_ward_number', 'locality', 'phone_number', 'whatsapp_number',
    'ration_card_no', 'house_type', 'ration_card_type'
  ] loop
    if not has_column_privilege('authenticated', 'public.house_details', v_col, 'INSERT') or
       not has_column_privilege('authenticated', 'public.house_details', v_col, 'UPDATE') then
      raise exception 'Security assertion failed: authenticated lacks required column privilege on public.house_details(%)', v_col;
    end if;
  end loop;

  -- Assertion 10: column-level privileges on public.members
  if not has_table_privilege('authenticated', 'public.members', 'SELECT') or
     not has_table_privilege('authenticated', 'public.members', 'DELETE') then
    raise exception 'Security assertion failed: authenticated lacks required SELECT or DELETE on public.members';
  end if;

  if has_column_privilege('authenticated', 'public.members', 'id', 'INSERT') or
     has_column_privilege('authenticated', 'public.members', 'id', 'UPDATE') or
     has_column_privilege('authenticated', 'public.members', 'created_at', 'INSERT') or
     has_column_privilege('authenticated', 'public.members', 'created_at', 'UPDATE') then
    raise exception 'Security assertion failed: authenticated has excessive write privileges on members generated columns';
  end if;

  foreach v_col in array array[
    'house_id', 'full_name', 'gender', 'age', 'relation', 'marital_status',
    'education', 'occupation', 'madrasa_education', 'disease', 'handicapped', 'remarks'
  ] loop
    if not has_column_privilege('authenticated', 'public.members', v_col, 'INSERT') or
       not has_column_privilege('authenticated', 'public.members', v_col, 'UPDATE') then
      raise exception 'Security assertion failed: authenticated lacks required column privilege on public.members(%)', v_col;
    end if;
  end loop;

  -- Assertion 11: staff and approval tables remain completely ungranted to client roles
  if exists (
    select 1
      from (values ('anon'), ('authenticated')) as client_roles(role_name)
      cross join (values
        ('public.approvals'),
        ('public.committee_members'),
        ('public.committee_member_phone_sync_operations')
      ) as protected_tables(table_name)
      cross join (values
        ('SELECT'),
        ('INSERT'),
        ('UPDATE'),
        ('DELETE'),
        ('TRUNCATE'),
        ('REFERENCES'),
        ('TRIGGER')
      ) as table_privileges(privilege_name)
     where has_table_privilege(
       client_roles.role_name::name,
       protected_tables.table_name,
       table_privileges.privilege_name
     )
  ) then
    raise exception 'Security assertion failed: staff or approval tables exposed to client roles';
  end if;
end;
$$;

commit;
