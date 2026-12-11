-- ============================================================================
-- Migration: 20261211180000_add_ward_localities.sql
-- Description:
--   Adds the newly requested localities as valid (ward, locality) pairs in
--   public.is_valid_mahall_ward_locality(...) and
--   public.claim_household_for_authenticated_user(...):
--     - Ward 1: 'Konganpara', 'Urunian Kulambu'
--     - Ward 3: 'Chovvana'
--     - Ward 4: 'Karinchapadi', 'Chovvana'
--   Preserves strict (ward, locality) pair validation so shared place names
--   spanning multiple wards (such as Chovvana and Konganpara) never collide,
--   and preserves existing security settings, ownership, and grants.
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- ============================================================================
-- 1. Preflight Verification & Owner Snapshot
-- ============================================================================
do $preconditions$
declare
  v_proc record;
  v_owner_oid oid;
begin
  select p.prosecdef, p.proconfig, p.proowner
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.is_valid_mahall_ward_locality(text, text)');

  if not found or
     v_proc.proconfig is null or
     not (v_proc.proconfig @> array['search_path=""']::text[]) then
    raise exception 'Preflight failed: public.is_valid_mahall_ward_locality missing or insecure';
  end if;

  v_owner_oid := v_proc.proowner;

  select p.prosecdef, p.proconfig, p.proowner
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)'
   );

  if not found or
     v_proc.prosecdef is distinct from true or
     v_proc.proconfig is null or
     not (v_proc.proconfig @> array['search_path=""']::text[]) then
    raise exception 'Preflight failed: public.claim_household_for_authenticated_user missing or insecure';
  end if;

  perform pg_catalog.set_config('mahall_localities.validator_owner_oid', v_owner_oid::text, true);
  perform pg_catalog.set_config('mahall_localities.claim_owner_oid', v_proc.proowner::text, true);
end;
$preconditions$;

-- ============================================================================
-- 2. Update public.is_valid_mahall_ward_locality(p_ward text, p_locality text)
-- ============================================================================
create or replace function public.is_valid_mahall_ward_locality(
  p_ward text,
  p_locality text
)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select exists (
    select 1
      from (
        values
          ('1', 'Naranath'),
          ('1', 'Melechola'),
          ('1', 'Blockpadi'),
          ('1', 'Pallipadi'),
          ('1', 'Konimukk'),
          ('1', 'Schoolpadi'),
          ('1', 'Kallaramkunnu'),
          ('1', 'Avathkattil Kulambu'),
          ('1', 'Mele Kalavu'),
          ('1', 'Konganpara'),
          ('1', 'Urunian Kulambu'),
          ('2', 'Konganpara'),
          ('2', 'Manakkalthodi'),
          ('2', 'Avathkattil'),
          ('2', 'Valiyakulam'),
          ('2', 'Pee paadam'),
          ('2', 'Nellisheri Mukk'),
          ('2', 'Kalakkapara Mukk'),
          ('2', 'Erikkinkode'),
          ('2', 'Mollakka School'),
          ('2', 'Veluthedath Mukk'),
          ('3', 'Thayyil Mukk'),
          ('3', 'Thekkepuram'),
          ('3', 'Poolenkunnan Kulambu'),
          ('3', 'Rahath Nagar'),
          ('3', 'Schoolpadi'),
          ('3', 'Mambatta kunnu'),
          ('3', 'Kallayi mukk'),
          ('3', 'Chovvana'),
          ('4', 'Punarppa'),
          ('4', 'Naranath'),
          ('4', 'porunnunparambu'),
          ('4', 'Blockpadi'),
          ('4', 'palliayal'),
          ('4', 'Thottathodi Kadavu'),
          ('4', 'Kallayi mukk'),
          ('4', 'pallipadi'),
          ('4', 'Kodumbally'),
          ('4', 'Karinchapadi'),
          ('4', 'Chovvana')
      ) as auth_map(ward, locality)
     where auth_map.ward = p_ward
       and auth_map.locality = p_locality
  );
$$;

revoke all on function public.is_valid_mahall_ward_locality(text, text)
  from public, anon, authenticated, service_role;

-- ============================================================================
-- 3. Update public.claim_household_for_authenticated_user(...) ward/locality map
-- ============================================================================
create or replace function public.claim_household_for_authenticated_user(
  p_mahall_house_number text,
  p_house_name text,
  p_head_name text,
  p_contact_phone text,
  p_whatsapp_number text default null,
  p_mahall_ward_number text default null,
  p_locality text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller_uid uuid := auth.uid();
  v_staff record;
  v_identity record;
  v_house record;
  v_staff_phone text;
  v_login_phone text;
  v_clean_contact_phone text;
  v_clean_whatsapp text;
  v_clean_house_number text;
  v_clean_house_name text;
  v_clean_head_name text;
  v_clean_ward text;
  v_clean_locality text;
  v_final_ward text;
  v_final_locality text;
  v_canonical_ward text;
  v_canonical_locality text;
  v_house_lock bigint;
begin
  -- 1. Reject unauthenticated requests
  if v_caller_uid is null then
    raise exception 'Unauthorized: caller must be authenticated';
  end if;

  -- 1b. Serialize per-user identity transitions against concurrent Committee removal
  perform pg_catalog.pg_advisory_xact_lock(771903, pg_catalog.hashtext(v_caller_uid::text));

  -- 2. Verify caller has an active Admin or Committee role in committee_members
  select id, user_id, phone_number, role, is_active
    into v_staff
    from public.committee_members
   where user_id = v_caller_uid;

  if not found then
    raise exception 'Forbidden: caller is not a registered staff member';
  end if;

  if v_staff.is_active is null or v_staff.is_active is not true then
    raise exception 'Forbidden: staff account is deactivated';
  end if;

  if v_staff.role is null or (v_staff.role <> 'admin' and v_staff.role <> 'committee') then
    raise exception 'Forbidden: caller does not have an active staff role (role must be admin or committee)';
  end if;

  -- 3. Retrieve login phone from user_phone_identities using authenticated UUID
  select user_id, phone_number
    into v_identity
    from public.user_phone_identities
   where user_id = v_caller_uid;

  if not found then
    raise exception 'Forbidden: no phone identity found for authenticated account';
  end if;

  if v_identity.phone_number is null or v_identity.phone_number !~ '^[6-9][0-9]{9}$' then
    raise exception 'Corrupted identity: invalid phone number in user_phone_identities';
  end if;

  v_login_phone := v_identity.phone_number;

  -- 4. Verify that the phone mapping matches the staff account's phone number
  v_staff_phone := regexp_replace(coalesce(v_staff.phone_number, ''), '\D', '', 'g');
  if length(v_staff_phone) = 11 and v_staff_phone like '0%' then
    v_staff_phone := substr(v_staff_phone, 2);
  elsif length(v_staff_phone) = 12 and v_staff_phone like '91%' then
    v_staff_phone := substr(v_staff_phone, 3);
  elsif length(v_staff_phone) = 13 and v_staff_phone like '091%' then
    v_staff_phone := substr(v_staff_phone, 4);
  end if;

  if v_staff_phone <> v_login_phone then
    raise exception 'Security violation: staff phone number does not match authenticated phone identity';
  end if;

  -- 5. Reject callers who already have a household_users relationship
  if exists (select 1 from public.household_users where user_id = v_caller_uid) then
    raise exception 'Conflict: authenticated user is already linked to a household';
  end if;

  -- 6. Reject conflicting or inconsistent identity mappings
  if exists (
    select 1
      from public.user_phone_identities
     where phone_number = v_login_phone
       and user_id <> v_caller_uid
  ) then
    raise exception 'Conflict: login phone identity is linked to another user account';
  end if;

  if exists (
    select 1
      from public.houses
     where phone_number = v_login_phone
  ) then
    raise exception 'Conflict: login phone number is already associated with an existing house';
  end if;

  if exists (
    select 1
      from public.committee_members
     where phone_number = v_login_phone
       and user_id <> v_caller_uid
  ) then
    raise exception 'Conflict: staff phone number is registered to another user account';
  end if;

  -- 7. Validate inputs
  if p_mahall_house_number is null or trim(p_mahall_house_number) = '' then
    raise exception 'Mahall house number cannot be empty';
  end if;

  if p_house_name is null or trim(p_house_name) = '' then
    raise exception 'House name cannot be empty';
  end if;

  if p_head_name is null or trim(p_head_name) = '' then
    raise exception 'Head of family name cannot be empty';
  end if;

  if p_contact_phone is null or trim(p_contact_phone) = '' then
    raise exception 'Household contact phone cannot be empty';
  end if;

  v_clean_contact_phone := regexp_replace(trim(p_contact_phone), '\D', '', 'g');
  if length(v_clean_contact_phone) = 11 and v_clean_contact_phone like '0%' then
    v_clean_contact_phone := substr(v_clean_contact_phone, 2);
  elsif length(v_clean_contact_phone) = 12 and v_clean_contact_phone like '91%' then
    v_clean_contact_phone := substr(v_clean_contact_phone, 3);
  elsif length(v_clean_contact_phone) = 13 and v_clean_contact_phone like '091%' then
    v_clean_contact_phone := substr(v_clean_contact_phone, 4);
  end if;

  if v_clean_contact_phone !~ '^[6-9][0-9]{9}$' then
    raise exception 'Invalid contact phone format: must be a 10-digit Indian mobile number';
  end if;

  if p_whatsapp_number is not null and trim(p_whatsapp_number) <> '' then
    v_clean_whatsapp := regexp_replace(trim(p_whatsapp_number), '\D', '', 'g');
    if length(v_clean_whatsapp) = 11 and v_clean_whatsapp like '0%' then
      v_clean_whatsapp := substr(v_clean_whatsapp, 2);
    elsif length(v_clean_whatsapp) = 12 and v_clean_whatsapp like '91%' then
      v_clean_whatsapp := substr(v_clean_whatsapp, 3);
    elsif length(v_clean_whatsapp) = 13 and v_clean_whatsapp like '091%' then
      v_clean_whatsapp := substr(v_clean_whatsapp, 4);
    end if;
    if v_clean_whatsapp !~ '^[6-9][0-9]{9}$' then
      raise exception 'Invalid WhatsApp number format: must be a 10-digit Indian mobile number';
    end if;
  else
    v_clean_whatsapp := null;
  end if;

  -- Canonical normalization: trim and uppercase house number
  v_clean_house_number := upper(trim(p_mahall_house_number));
  if length(v_clean_house_number) = 0 then
    raise exception 'Mahall house number cannot be empty';
  end if;
  if length(v_clean_house_number) > 20 then
    raise exception 'Mahall house number exceeds maximum length of 20 characters';
  end if;

  v_clean_house_name := trim(p_house_name);
  v_clean_head_name := trim(p_head_name);
  v_clean_ward := nullif(trim(coalesce(p_mahall_ward_number, '')), '');
  v_clean_locality := nullif(trim(coalesce(p_locality, '')), '');

  -- 8. Advisory lock on canonical house number (Namespace 2102)
  v_house_lock := (2102::bigint << 32) | (pg_catalog.hashtext('house:' || v_clean_house_number)::bigint & 4294967295::bigint);
  perform pg_catalog.pg_advisory_xact_lock(v_house_lock);

  -- 9. Auto-provision official house record if not already present
  insert into public.houses (
    mahall_house_number,
    status,
    is_approved,
    created_at
  )
  values (
    v_clean_house_number,
    'unclaimed',
    false,
    now()
  )
  on conflict ((upper(trim(mahall_house_number)))) do nothing;

  -- 10. Lock and verify the target house row
  select id, mahall_house_number, status, phone_number,
         mahall_ward_number, locality
    into v_house
    from public.houses
   where upper(trim(mahall_house_number)) = v_clean_house_number
     for update;

  if not found then
    raise exception 'Official house record not found for Mahall house number: %', v_clean_house_number;
  end if;

  -- 11. Eligibility checks: Never claim an already-owned or archived house
  if v_house.status = 'archived' then
    raise exception 'House is archived and cannot be claimed';
  end if;

  if v_house.status <> 'unclaimed' then
    raise exception 'House is not in unclaimed state (current status: %)', v_house.status;
  end if;

  if v_house.phone_number is not null then
    raise exception 'House already has an associated phone number';
  end if;

  if exists (select 1 from public.household_users where house_id = v_house.id) then
    raise exception 'House is already mapped to a user';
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

  -- 12. Resolve, validate, and preserve ward and locality
  if v_house.mahall_ward_number is not null then
    if v_clean_ward is not null and v_clean_ward <> v_house.mahall_ward_number then
      raise exception 'Submitted ward (%) conflicts with official house ward (%)',
        v_clean_ward, v_house.mahall_ward_number;
    end if;
    v_final_ward := v_house.mahall_ward_number;
  else
    if v_clean_ward is null then
      raise exception 'Mahall ward number is required';
    end if;
    v_final_ward := v_clean_ward;
  end if;

  if v_house.locality is not null then
    if v_clean_locality is not null and lower(trim(v_clean_locality)) <> lower(trim(v_house.locality)) then
      raise exception 'Submitted locality (%) conflicts with official house locality (%)',
        v_clean_locality, v_house.locality;
    end if;
    v_final_locality := v_house.locality;
  else
    if v_clean_locality is null then
      raise exception 'Locality is required';
    end if;
    v_final_locality := v_clean_locality;
  end if;

  -- Authoritative ward/locality mapping validation
  -- Validates the combination, not the locality independently, preserving repeated localities across wards
  select auth_map.ward, auth_map.locality
    into v_canonical_ward, v_canonical_locality
    from (
      values
        ('1', 'Naranath'),
        ('1', 'Melechola'),
        ('1', 'Blockpadi'),
        ('1', 'Pallipadi'),
        ('1', 'Konimukk'),
        ('1', 'Schoolpadi'),
        ('1', 'Kallaramkunnu'),
        ('1', 'Avathkattil Kulambu'),
        ('1', 'Mele Kalavu'),
        ('1', 'Konganpara'),
        ('1', 'Urunian Kulambu'),
        ('2', 'Konganpara'),
        ('2', 'Manakkalthodi'),
        ('2', 'Avathkattil'),
        ('2', 'Valiyakulam'),
        ('2', 'Pee paadam'),
        ('2', 'Nellisheri Mukk'),
        ('2', 'Kalakkapara Mukk'),
        ('2', 'Erikkinkode'),
        ('2', 'Mollakka School'),
        ('2', 'Veluthedath Mukk'),
        ('3', 'Thayyil Mukk'),
        ('3', 'Thekkepuram'),
        ('3', 'Poolenkunnan Kulambu'),
        ('3', 'Rahath Nagar'),
        ('3', 'Schoolpadi'),
        ('3', 'Mambatta kunnu'),
        ('3', 'Kallayi mukk'),
        ('3', 'Chovvana'),
        ('4', 'Punarppa'),
        ('4', 'Naranath'),
        ('4', 'porunnunparambu'),
        ('4', 'Blockpadi'),
        ('4', 'palliayal'),
        ('4', 'Thottathodi Kadavu'),
        ('4', 'Kallayi mukk'),
        ('4', 'pallipadi'),
        ('4', 'Kodumbally'),
        ('4', 'Karinchapadi'),
        ('4', 'Chovvana')
    ) as auth_map(ward, locality)
   where auth_map.ward = v_final_ward
     and lower(trim(auth_map.locality)) = lower(trim(v_final_locality))
   limit 1;

  if v_canonical_ward is null or v_canonical_locality is null then
    raise exception 'Invalid ward/locality combination: Ward "%", Locality "%" is not recognized by the Mahall Committee',
      v_final_ward, v_final_locality;
  end if;

  v_final_locality := coalesce(v_house.locality, v_canonical_locality);
  v_final_ward := coalesce(v_house.mahall_ward_number, v_canonical_ward);

  -- 13. Update public.houses to initial DRAFT state with login phone
  update public.houses
     set phone_number = v_login_phone,
         status = 'draft',
         is_approved = false,
         claimed_at = now(),
         mahall_ward_number = v_final_ward,
         locality = v_final_locality
   where id = v_house.id;

  -- 14. Insert authenticated user's household_users relationship atomically
  insert into public.household_users (user_id, house_id)
  values (v_caller_uid, v_house.id);

  -- 15. Create required initial house_details record
  insert into public.house_details (
    house_id,
    mahall_house_number,
    house_name,
    head_name,
    phone_number,
    whatsapp_number,
    mahall_ward_number,
    locality
  )
  values (
    v_house.id,
    v_house.mahall_house_number,
    v_clean_house_name,
    v_clean_head_name,
    v_clean_contact_phone,
    v_clean_whatsapp,
    v_final_ward,
    v_final_locality
  );

  return jsonb_build_object(
    'success', true,
    'house_id', v_house.id,
    'mahall_house_number', v_house.mahall_house_number,
    'status', 'draft',
    'message', 'Household successfully claimed in draft status'
  );
end;
$$;

revoke all on function public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)
  from public, anon, service_role;
grant execute on function public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)
  to authenticated;

-- ============================================================================
-- 4. Ownership Alignment & Postconditions
-- ============================================================================
do $ownership_and_postconditions$
declare
  v_val_owner text;
  v_claim_owner text;
  v_proc record;
begin
  v_val_owner := pg_catalog.pg_get_userbyid(pg_catalog.current_setting('mahall_localities.validator_owner_oid')::oid);
  v_claim_owner := pg_catalog.pg_get_userbyid(pg_catalog.current_setting('mahall_localities.claim_owner_oid')::oid);

  execute pg_catalog.format(
    'alter function public.is_valid_mahall_ward_locality(text, text) owner to %I',
    v_val_owner
  );
  execute pg_catalog.format(
    'alter function public.claim_household_for_authenticated_user(text, text, text, text, text, text, text) owner to %I',
    v_claim_owner
  );

  if not public.is_valid_mahall_ward_locality('1', 'Konganpara') or
     not public.is_valid_mahall_ward_locality('1', 'Urunian Kulambu') or
     not public.is_valid_mahall_ward_locality('3', 'Chovvana') or
     not public.is_valid_mahall_ward_locality('4', 'Karinchapadi') or
     not public.is_valid_mahall_ward_locality('4', 'Chovvana') or
     public.is_valid_mahall_ward_locality('2', 'Chovvana') or
     public.is_valid_mahall_ward_locality('3', 'Karinchapadi') then
    raise exception 'Postcondition failed: (ward, locality) pair validation check failed';
  end if;

  select p.prosecdef, p.proconfig
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)'
   );

  if not found or
     v_proc.prosecdef is distinct from true or
     v_proc.proconfig is null or
     not (v_proc.proconfig @> array['search_path=""']::text[]) or
     not has_function_privilege('authenticated', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('service_role', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') then
    raise exception 'Postcondition failed: claim_household_for_authenticated_user security or grants invalid';
  end if;
end;
$ownership_and_postconditions$;

commit;
