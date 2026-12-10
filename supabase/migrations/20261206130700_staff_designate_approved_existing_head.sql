begin;

do $preconditions$
declare
  v_proc record;
  v_hash text;
begin
  if pg_catalog.to_regclass('public.houses') is null or
     pg_catalog.to_regclass('public.house_details') is null or
     pg_catalog.to_regclass('public.members') is null or
     pg_catalog.to_regclass('public.committee_members') is null then
    raise exception 'Required household or staff table is missing';
  end if;

  if pg_catalog.to_regclass('public.staff_existing_head_designation_audit') is not null or
     pg_catalog.to_regprocedure(
       'public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)'
     ) is not null then
    raise exception 'Stage 2B audit table or function already exists';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.houses'::regclass
       and attname in ('status', 'is_approved')
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 2
  ) or not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.house_details'::regclass
       and attname in (
         'id',
         'house_id',
         'head_name',
         'expected_member_count',
         'row_version',
         'updated_at'
       )
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 6
  ) or not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.members'::regclass
       and attname in (
         'id',
         'house_id',
         'relation',
         'full_name',
         'gender',
         'row_version',
         'updated_at'
       )
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 7
  ) or not exists (
    select 1
      from pg_catalog.pg_attribute
     where attrelid = 'public.committee_members'::regclass
       and attname in ('user_id', 'role', 'is_active')
       and not attisdropped
     group by attrelid
    having count(distinct attname) = 3
  ) then
    raise exception 'Required household, member, or staff columns are missing';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_index as i
     where i.indrelid = 'public.house_details'::regclass
       and i.indisunique
       and i.indisvalid
       and i.indpred is null
       and i.indnkeyatts = 1
       and i.indkey[0] = (
         select a.attnum
           from pg_catalog.pg_attribute as a
          where a.attrelid = 'public.house_details'::regclass
            and a.attname = 'house_id'
            and not a.attisdropped
       )
  ) then
    raise exception 'A unique house_details.house_id constraint or index is required';
  end if;

  if pg_catalog.to_regprocedure('public.acquire_household_mutation_locks(uuid)') is null or
     pg_catalog.to_regprocedure('public.compute_household_completeness(uuid)') is null or
     pg_catalog.to_regprocedure(
       'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)'
     ) is null or
     pg_catalog.to_regprocedure(
       'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)'
     ) is null or
     pg_catalog.to_regprocedure(
       'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)'
     ) is null or
     pg_catalog.to_regprocedure('public.delete_member_safely(uuid, uuid, bigint)') is null then
    raise exception 'Required household mutation, completeness, or protection function is missing';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_index as i
      join pg_catalog.pg_class as index_class
        on index_class.oid = i.indexrelid
      join pg_catalog.pg_namespace as index_namespace
        on index_namespace.oid = index_class.relnamespace
      join pg_catalog.pg_am as access_method
        on access_method.oid = index_class.relam
      join pg_catalog.pg_attribute as key_attribute
        on key_attribute.attrelid = i.indrelid
       and key_attribute.attnum = i.indkey[0]
      join pg_catalog.pg_opclass as key_opclass
        on key_opclass.oid = i.indclass[0]
     where i.indrelid = 'public.members'::regclass
       and index_namespace.nspname = 'public'
       and index_class.relname = 'idx_members_one_head_per_house'
       and i.indisunique
       and i.indisvalid
       and i.indisready
       and i.indislive
       and i.indimmediate
       and not i.indisprimary
       and not i.indisexclusion
       and i.indnkeyatts = 1
       and i.indnatts = 1
       and key_attribute.attname = 'house_id'
       and key_attribute.attnum > 0
       and not key_attribute.attisdropped
       and access_method.amname = 'btree'
       and key_opclass.opcname = 'uuid_ops'
       and key_opclass.opcnamespace = 'pg_catalog'::regnamespace
       and key_opclass.opcmethod = access_method.oid
       and key_opclass.opcintype = 'pg_catalog.uuid'::regtype
       and i.indcollation[0] = 0
       and i.indoption[0] = 0
       and i.indpred is not null
       and pg_catalog.strpos(
         pg_catalog.lower(pg_catalog.pg_get_expr(i.indpred, i.indrelid)),
         '__mahall_canonical_head_literal__'
       ) = 0
       and pg_catalog.regexp_replace(
         pg_catalog.regexp_replace(
           pg_catalog.btrim(
             pg_catalog.regexp_replace(
               pg_catalog.lower(
                 case
                   when pg_catalog.strpos(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head''::text'
                   ) > 0 then pg_catalog.replace(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head''::text',
                     '''__mahall_canonical_head_literal__'''
                   )
                   when pg_catalog.strpos(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head'''
                   ) > 0
                    and pg_catalog.strpos(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head''::'
                   ) = 0 then pg_catalog.replace(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head''',
                     '''__mahall_canonical_head_literal__'''
                   )
                   else null
                 end
               ),
               '[[:space:]]+',
               ' ',
               'g'
             )
           ),
           '(^|[^[:alnum:]_."$])pg_catalog[.]btrim\(',
           '\1btrim(',
           'g'
         ),
         '(^|[^[:alnum:]_."$])pg_catalog[.]lower\(',
         '\1lower(',
         'g'
       ) in (
         '((relation is not null) and (lower(btrim(relation)) = ''__mahall_canonical_head_literal__''))',
         '(relation is not null) and (lower(btrim(relation)) = ''__mahall_canonical_head_literal__'')',
         'relation is not null and lower(btrim(relation)) = ''__mahall_canonical_head_literal__'''
       )
  ) then
    raise exception 'The canonical one-Head-per-household unique index is missing or invalid';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_trigger as t
     where t.tgrelid = 'public.members'::regclass
       and t.tgname = 'trg_z_members_autosave_metadata'
       and not t.tgisinternal
       and t.tgenabled in ('O', 'A')
  ) or not exists (
    select 1
      from pg_catalog.pg_trigger as t
     where t.tgrelid = 'public.house_details'::regclass
       and t.tgname = 'trg_z_house_details_autosave_metadata'
       and not t.tgisinternal
       and t.tgenabled in ('O', 'A')
  ) then
    raise exception 'The member or house-details row-version metadata trigger is missing or disabled';
  end if;

  select p.prosecdef, p.proconfig, p.prorettype
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.acquire_household_mutation_locks(uuid)'
   );
  if not found or
     v_proc.prosecdef is distinct from true or
     v_proc.proconfig is null or
     not (v_proc.proconfig @> array['search_path=""']::text[]) or
     v_proc.prorettype <> 'pg_catalog.jsonb'::regtype then
    raise exception 'Household lock helper must remain SECURITY DEFINER with an empty search_path';
  end if;

  select p.prosecdef, p.proconfig, p.prorettype
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.compute_household_completeness(uuid)'
   );
  if not found or
     v_proc.prosecdef is distinct from true or
     v_proc.proconfig is null or
     not (v_proc.proconfig @> array['search_path=""']::text[]) or
     v_proc.prorettype <> 'pg_catalog.jsonb'::regtype then
    raise exception 'Household completeness helper must remain SECURITY DEFINER with an empty search_path';
  end if;

  select p.prosecdef, p.proconfig
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)'
   );
  if not found or
     v_proc.prosecdef is distinct from true or
     v_proc.proconfig is null or
     not (v_proc.proconfig @> array['search_path=""']::text[]) then
    raise exception 'Existing legacy Head-insert RPC security configuration has drifted';
  end if;

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)'
   );
  if v_hash is null then
    raise exception 'Could not snapshot autosave_member';
  end if;
  perform pg_catalog.set_config('mahall_stage2b.autosave_member_hash', v_hash, true);

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.delete_member_safely(uuid, uuid, bigint)'
   );
  if v_hash is null then
    raise exception 'Could not snapshot delete_member_safely';
  end if;
  perform pg_catalog.set_config('mahall_stage2b.delete_member_hash', v_hash, true);

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)'
   );
  if v_hash is null then
    raise exception 'Could not snapshot the legacy Head-insert RPC';
  end if;
  perform pg_catalog.set_config('mahall_stage2b.legacy_head_rpc_hash', v_hash, true);

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)'
   );
  if v_hash is null then
    raise exception 'Could not snapshot the legacy member insert helper';
  end if;
  perform pg_catalog.set_config('mahall_stage2b.legacy_insert_helper_hash', v_hash, true);

  select pg_catalog.md5(pg_catalog.pg_get_indexdef(i.indexrelid))
    into v_hash
    from pg_catalog.pg_index as i
   where i.indexrelid = pg_catalog.to_regclass('public.idx_members_one_head_per_house')
     and i.indisunique
     and i.indisvalid;
  if v_hash is null then
    raise exception 'Could not snapshot the one-Head-per-household unique index';
  end if;
  perform pg_catalog.set_config('mahall_stage2b.head_index_hash', v_hash, true);
end;
$preconditions$;

create table public.staff_existing_head_designation_audit (
  id uuid primary key default pg_catalog.gen_random_uuid(),
  staff_user_id uuid not null,
  house_id uuid not null,
  member_id uuid not null,
  previous_relation text,
  new_relation text not null check (new_relation = 'Head'),
  created_at timestamptz not null default pg_catalog.now()
);

alter table public.staff_existing_head_designation_audit
  enable row level security;

create or replace function public.staff_designate_approved_existing_head(
  p_staff_user_id uuid,
  p_house_id uuid,
  p_member_id uuid,
  p_expected_member_row_version bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff_role text;
  v_staff_active boolean;
  v_locks jsonb;
  v_house_status text;
  v_is_approved boolean;
  v_details_count integer;
  v_details public.house_details%rowtype;
  v_updated_details public.house_details%rowtype;
  v_member public.members%rowtype;
  v_updated_member public.members%rowtype;
  v_previous_relation text;
  v_completeness jsonb;
  v_audit_id uuid;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null or p_member_id is null then
    raise exception 'Valid household and member IDs are required'
      using errcode = '22023';
  end if;

  if p_expected_member_row_version is null or p_expected_member_row_version < 1 then
    raise exception 'Valid expected_member_row_version is required'
      using errcode = '40001';
  end if;

  select cm.role, cm.is_active
    into v_staff_role, v_staff_active
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

  if not found or
     coalesce(v_staff_active, false) is false or
     v_staff_role is null or
     v_staff_role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_house_status := coalesce(v_locks ->> 'status', '');
  v_is_approved := coalesce((v_locks ->> 'is_approved')::boolean, false);

  if v_house_status <> 'approved' or not v_is_approved then
    raise exception 'Existing Head designation is restricted to Approved households'
      using errcode = 'P0004';
  end if;

  select count(*)::integer
    into v_details_count
    from public.house_details as hd
   where hd.house_id = p_house_id;

  if v_details_count <> 1 then
    raise exception 'Exactly one household details record is required'
      using errcode = 'P0002';
  end if;

  select hd.*
    into v_details
    from public.house_details as hd
   where hd.house_id = p_house_id
   order by hd.id
   limit 1;

  if not found then
    raise exception 'Household details record was not found'
      using errcode = 'P0002';
  end if;

  if v_details.expected_member_count is null then
    raise exception 'This correction requires a configured expected member count'
      using errcode = 'P0004';
  end if;

  select m.*
    into v_member
    from public.members as m
   where m.id = p_member_id
     and m.house_id = p_house_id
     for update;

  if not found then
    raise exception 'Member record was not found in this household'
      using errcode = 'P0002';
  end if;

  if v_member.row_version <> p_expected_member_row_version then
    raise exception 'Member record changed elsewhere; reload before correcting the Head designation.'
      using errcode = '40001';
  end if;

  if v_member.relation is not null and pg_catalog.btrim(v_member.relation) <> '' then
    raise exception 'Only a member with a NULL or blank relation can be designated as Head'
      using errcode = 'P0004';
  end if;

  if nullif(pg_catalog.btrim(coalesce(v_member.full_name, '')), '') is null then
    raise exception 'The existing member must have a non-empty full name'
      using errcode = 'P0004';
  end if;

  if v_member.gender is null or v_member.gender not in ('Male', 'Female', 'Other') then
    raise exception 'The existing member must have a valid gender before Head designation'
      using errcode = 'P0004';
  end if;

  if nullif(pg_catalog.btrim(coalesce(v_details.head_name, '')), '') is null or
     pg_catalog.lower(pg_catalog.btrim(v_member.full_name)) is distinct from
       pg_catalog.lower(pg_catalog.btrim(v_details.head_name)) then
    raise exception 'Existing member name must match the household Head name'
      using errcode = 'P0004';
  end if;

  if exists (
    select 1
      from public.members as other_member
     where other_member.house_id = p_house_id
       and other_member.id <> p_member_id
       and other_member.relation is not null
       and pg_catalog.lower(pg_catalog.btrim(other_member.relation)) = 'head'
  ) then
    raise exception 'A different Household Head record already exists'
      using errcode = '23505';
  end if;

  v_previous_relation := v_member.relation;

  update public.members as m
     set relation = 'Head'
   where m.id = p_member_id
     and m.house_id = p_house_id
     and m.row_version = p_expected_member_row_version
     and (m.relation is null or pg_catalog.btrim(m.relation) = '')
  returning m.* into v_updated_member;

  if not found then
    raise exception 'Member record changed elsewhere; reload before correcting the Head designation.'
      using errcode = '40001';
  end if;

  if v_details.head_name is distinct from v_updated_member.full_name then
    update public.house_details as hd
       set head_name = v_updated_member.full_name
     where hd.id = v_details.id
       and hd.house_id = p_house_id
       and hd.row_version = v_details.row_version
    returning hd.* into v_updated_details;

    if not found then
      raise exception 'Household details changed concurrently; reload and try again.'
        using errcode = '40001';
    end if;
  else
    v_updated_details := v_details;
  end if;

  v_completeness := public.compute_household_completeness(p_house_id);

  if coalesce((v_completeness ->> 'head_member_count')::integer, 0) <> 1 or
     (v_completeness ->> 'head_member_id') is distinct from p_member_id::text or
     (v_completeness ->> 'head_member_valid') is distinct from 'true' or
     (v_completeness ->> 'head_name_matches') is distinct from 'true' then
    raise exception 'Head designation did not satisfy household completeness invariants'
      using errcode = '23514';
  end if;

  insert into public.staff_existing_head_designation_audit (
    staff_user_id,
    house_id,
    member_id,
    previous_relation,
    new_relation
  )
  values (
    p_staff_user_id,
    p_house_id,
    p_member_id,
    v_previous_relation,
    'Head'
  )
  returning id into v_audit_id;

  return pg_catalog.jsonb_build_object(
    'success', true,
    'audit_id', v_audit_id,
    'member', pg_catalog.jsonb_build_object(
      'id', v_updated_member.id,
      'house_id', v_updated_member.house_id,
      'relation', v_updated_member.relation,
      'row_version', v_updated_member.row_version,
      'updated_at', v_updated_member.updated_at
    ),
    'details', pg_catalog.jsonb_build_object(
      'id', v_updated_details.id,
      'head_name', v_updated_details.head_name,
      'expected_member_count', v_updated_details.expected_member_count,
      'row_version', v_updated_details.row_version,
      'updated_at', v_updated_details.updated_at
    ),
    'household', pg_catalog.jsonb_build_object(
      'id', p_house_id,
      'status', v_house_status,
      'is_approved', v_is_approved
    ),
    'completeness', v_completeness
  );
end;
$$;

do $ownership$
declare
  v_owner_name text;
begin
  select pg_catalog.pg_get_userbyid(p.proowner)
    into v_owner_name
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)'
   );

  if v_owner_name is null then
    raise exception 'Could not determine the established staff RPC owner';
  end if;

  execute pg_catalog.format(
    'alter table public.staff_existing_head_designation_audit owner to %I',
    v_owner_name
  );
  execute pg_catalog.format(
    'alter function public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint) owner to %I',
    v_owner_name
  );
end;
$ownership$;

revoke all on table public.staff_existing_head_designation_audit
  from public, anon, authenticated, service_role;
revoke all on function public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)
  from public, anon, authenticated, service_role;
grant execute on function public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)
  to service_role;

do $postconditions$
declare
  v_proc record;
  v_hash text;
  v_source text;
  v_owner oid;
  v_audit_owner oid;
begin
  select p.prosecdef, p.proconfig, p.proowner, p.prorettype,
         p.proargnames
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)'
   );

  if not found or
     v_proc.prosecdef is distinct from true or
     v_proc.proconfig is null or
     not (v_proc.proconfig @> array['search_path=""']::text[]) or
     v_proc.prorettype <> 'pg_catalog.jsonb'::regtype or
     v_proc.proargnames is distinct from array[
       'p_staff_user_id',
       'p_house_id',
       'p_member_id',
       'p_expected_member_row_version'
     ]::text[] then
    raise exception 'New RPC signature, return type, SECURITY DEFINER, or search_path postcondition failed';
  end if;

  select p.proowner
    into v_owner
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)'
   );
  select c.relowner
    into v_audit_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.staff_existing_head_designation_audit'::regclass;

  if v_proc.proowner is distinct from v_owner or v_audit_owner is distinct from v_owner then
    raise exception 'New RPC and audit table must use the established staff RPC owner';
  end if;

  if not has_function_privilege(
       'service_role',
       'public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'authenticated',
       'public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'anon',
       'public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'public',
       'public.staff_designate_approved_existing_head(uuid, uuid, uuid, bigint)',
       'EXECUTE'
     ) then
    raise exception 'New RPC EXECUTE grants are not restricted to service_role';
  end if;

  if has_function_privilege(
       'public',
       'public.acquire_household_mutation_locks(uuid)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'anon',
       'public.acquire_household_mutation_locks(uuid)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'authenticated',
       'public.acquire_household_mutation_locks(uuid)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'service_role',
       'public.acquire_household_mutation_locks(uuid)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'public',
       'public.compute_household_completeness(uuid)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'anon',
       'public.compute_household_completeness(uuid)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'authenticated',
       'public.compute_household_completeness(uuid)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'service_role',
       'public.compute_household_completeness(uuid)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'public',
       'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'anon',
       'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'authenticated',
       'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'service_role',
       'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)',
       'EXECUTE'
     ) then
    raise exception 'An internal household helper has an unexpected external EXECUTE grant';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_class as c
     where c.oid = 'public.staff_existing_head_designation_audit'::regclass
       and c.relrowsecurity
  ) or
     has_table_privilege('anon', 'public.staff_existing_head_designation_audit', 'SELECT') or
     has_table_privilege('authenticated', 'public.staff_existing_head_designation_audit', 'SELECT') or
     has_table_privilege('service_role', 'public.staff_existing_head_designation_audit', 'SELECT') or
     has_table_privilege('anon', 'public.staff_existing_head_designation_audit', 'INSERT') or
     has_table_privilege('authenticated', 'public.staff_existing_head_designation_audit', 'INSERT') or
     has_table_privilege('service_role', 'public.staff_existing_head_designation_audit', 'INSERT') or
     has_table_privilege('anon', 'public.staff_existing_head_designation_audit', 'UPDATE') or
     has_table_privilege('authenticated', 'public.staff_existing_head_designation_audit', 'UPDATE') or
     has_table_privilege('service_role', 'public.staff_existing_head_designation_audit', 'UPDATE') or
     has_table_privilege('anon', 'public.staff_existing_head_designation_audit', 'DELETE') or
     has_table_privilege('authenticated', 'public.staff_existing_head_designation_audit', 'DELETE') or
     has_table_privilege('service_role', 'public.staff_existing_head_designation_audit', 'DELETE') or
     has_table_privilege('anon', 'public.staff_existing_head_designation_audit', 'TRUNCATE') or
     has_table_privilege('authenticated', 'public.staff_existing_head_designation_audit', 'TRUNCATE') or
     has_table_privilege('service_role', 'public.staff_existing_head_designation_audit', 'TRUNCATE') or
     has_table_privilege('anon', 'public.staff_existing_head_designation_audit', 'REFERENCES') or
     has_table_privilege('authenticated', 'public.staff_existing_head_designation_audit', 'REFERENCES') or
     has_table_privilege('service_role', 'public.staff_existing_head_designation_audit', 'REFERENCES') or
     has_table_privilege('anon', 'public.staff_existing_head_designation_audit', 'TRIGGER') or
     has_table_privilege('authenticated', 'public.staff_existing_head_designation_audit', 'TRIGGER') or
     has_table_privilege('service_role', 'public.staff_existing_head_designation_audit', 'TRIGGER') or
     exists (
       select 1
         from pg_catalog.pg_policies as p
        where p.schemaname = 'public'
          and p.tablename = 'staff_existing_head_designation_audit'
     ) then
    raise exception 'Audit table RLS or direct-access restrictions are incorrect';
  end if;

  select pg_catalog.md5(p.prosrc), p.prosrc
    into v_hash, v_source
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)'
   );
  if v_hash is distinct from pg_catalog.current_setting(
       'mahall_stage2b.autosave_member_hash'
     ) or
     pg_catalog.strpos(
       v_source,
       'Existing member relationship cannot be changed to Head after submission.'
     ) = 0 or
     pg_catalog.strpos(
       v_source,
       'Household Head designation cannot be removed or reassigned here.'
     ) = 0 or
     not has_function_privilege(
       'authenticated',
       'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'service_role',
       'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'anon',
       'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'public',
       'public.autosave_member(uuid, uuid, boolean, bigint, jsonb)',
       'EXECUTE'
     ) then
    raise exception 'autosave_member Head-conversion protection changed';
  end if;

  select pg_catalog.md5(p.prosrc), p.prosrc
    into v_hash, v_source
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.delete_member_safely(uuid, uuid, bigint)'
   );
  if v_hash is distinct from pg_catalog.current_setting(
       'mahall_stage2b.delete_member_hash'
     ) or
     pg_catalog.strpos(
       v_source,
       'The Household Head record cannot be deleted directly.'
     ) = 0 or
     not has_function_privilege(
       'authenticated',
       'public.delete_member_safely(uuid, uuid, bigint)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'service_role',
       'public.delete_member_safely(uuid, uuid, bigint)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'anon',
       'public.delete_member_safely(uuid, uuid, bigint)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'public',
       'public.delete_member_safely(uuid, uuid, bigint)',
       'EXECUTE'
     ) then
    raise exception 'Existing Head deletion protection changed';
  end if;

  select pg_catalog.md5(p.prosrc)
    into v_hash
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)'
   );
  if v_hash is distinct from pg_catalog.current_setting(
       'mahall_stage2b.legacy_head_rpc_hash'
     ) then
    raise exception 'Existing legacy Head-insert RPC changed';
  end if;

  select pg_catalog.md5(p.prosrc), p.prosrc
    into v_hash, v_source
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure(
     'public.insert_legacy_approved_member_internal(uuid, uuid, bigint, jsonb, boolean)'
   );
  if v_hash is distinct from pg_catalog.current_setting(
       'mahall_stage2b.legacy_insert_helper_hash'
     ) or
     pg_catalog.strpos(
       v_source,
       'Legacy approved member addition is only allowed while expected_member_count is unset (NULL).'
     ) = 0 or
     not has_function_privilege(
       'service_role',
       'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'authenticated',
       'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'anon',
       'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)',
       'EXECUTE'
     ) or
     has_function_privilege(
       'public',
       'public.staff_add_legacy_approved_head_member(uuid, uuid, bigint, jsonb)',
       'EXECUTE'
     ) then
    raise exception 'Existing legacy insert scope or NULL-count restriction changed';
  end if;

  select pg_catalog.md5(pg_catalog.pg_get_indexdef(i.indexrelid))
    into v_hash
    from pg_catalog.pg_index as i
   where i.indexrelid = pg_catalog.to_regclass('public.idx_members_one_head_per_house')
     and i.indisunique
     and i.indisvalid;
  if v_hash is distinct from pg_catalog.current_setting(
       'mahall_stage2b.head_index_hash'
     ) then
    raise exception 'Existing one-Head-per-household unique index changed';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_index as i
      join pg_catalog.pg_class as index_class
        on index_class.oid = i.indexrelid
      join pg_catalog.pg_namespace as index_namespace
        on index_namespace.oid = index_class.relnamespace
      join pg_catalog.pg_am as access_method
        on access_method.oid = index_class.relam
      join pg_catalog.pg_attribute as key_attribute
        on key_attribute.attrelid = i.indrelid
       and key_attribute.attnum = i.indkey[0]
      join pg_catalog.pg_opclass as key_opclass
        on key_opclass.oid = i.indclass[0]
     where i.indrelid = 'public.members'::regclass
       and index_namespace.nspname = 'public'
       and index_class.relname = 'idx_members_one_head_per_house'
       and i.indisunique
       and i.indisvalid
       and i.indisready
       and i.indislive
       and i.indimmediate
       and not i.indisprimary
       and not i.indisexclusion
       and i.indnkeyatts = 1
       and i.indnatts = 1
       and key_attribute.attname = 'house_id'
       and key_attribute.attnum > 0
       and not key_attribute.attisdropped
       and access_method.amname = 'btree'
       and key_opclass.opcname = 'uuid_ops'
       and key_opclass.opcnamespace = 'pg_catalog'::regnamespace
       and key_opclass.opcmethod = access_method.oid
       and key_opclass.opcintype = 'pg_catalog.uuid'::regtype
       and i.indcollation[0] = 0
       and i.indoption[0] = 0
       and i.indpred is not null
       and pg_catalog.strpos(
         pg_catalog.lower(pg_catalog.pg_get_expr(i.indpred, i.indrelid)),
         '__mahall_canonical_head_literal__'
       ) = 0
       and pg_catalog.regexp_replace(
         pg_catalog.regexp_replace(
           pg_catalog.btrim(
             pg_catalog.regexp_replace(
               pg_catalog.lower(
                 case
                   when pg_catalog.strpos(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head''::text'
                   ) > 0 then pg_catalog.replace(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head''::text',
                     '''__mahall_canonical_head_literal__'''
                   )
                   when pg_catalog.strpos(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head'''
                   ) > 0
                    and pg_catalog.strpos(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head''::'
                   ) = 0 then pg_catalog.replace(
                     pg_catalog.pg_get_expr(i.indpred, i.indrelid),
                     '''head''',
                     '''__mahall_canonical_head_literal__'''
                   )
                   else null
                 end
               ),
               '[[:space:]]+',
               ' ',
               'g'
             )
           ),
           '(^|[^[:alnum:]_."$])pg_catalog[.]btrim\(',
           '\1btrim(',
           'g'
         ),
         '(^|[^[:alnum:]_."$])pg_catalog[.]lower\(',
         '\1lower(',
         'g'
       ) in (
         '((relation is not null) and (lower(btrim(relation)) = ''__mahall_canonical_head_literal__''))',
         '(relation is not null) and (lower(btrim(relation)) = ''__mahall_canonical_head_literal__'')',
         'relation is not null and lower(btrim(relation)) = ''__mahall_canonical_head_literal__'''
       )
  ) then
    raise exception 'The canonical one-Head-per-household unique index postcondition failed';
  end if;
end;
$postconditions$;

commit;
