-- ============================================================================
-- Migration: 20261130195000_remove_is_committee_managed.sql
-- Description: Permanently removes offline committee-managed household mode
--              (public.houses.is_committee_managed) from the database schema,
--              household claim/release RPCs, backup snapshot RPC, and existing
--              houses backup snapshot JSON payloads.
--
-- Safety & Preservation:
-- - Atomic transaction with local lock_timeout and explicit table locks.
-- - Aborts immediately if any row has is_committee_managed = true.
-- - Preserves exact signatures, argument defaults, SECURITY DEFINER, empty
--   search_path, ownership, grants/revokes, authorization, concurrency locks,
--   and return structures of claim_household_for_user,
--   claim_household_for_authenticated_user, release_household_claim, and
--   create_backup_export_snapshot.
-- - Preserves previous removal of public.house_details.ration_card_no and full
--   preservation of ration_card_type.
-- - Preserves all houses, household_users, house_details, members, approvals,
--   RLS policies, indexes, constraints, triggers, and grants (hardening
--   household_users_user_id_fkey to ON DELETE RESTRICT to protect shared
--   household/staff Auth identities).
-- - Drops is_committee_managed with RESTRICT (never CASCADE, never DROP IF EXISTS).
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- Acquire locks in consistent parent-to-child order before validation and mutation
lock table public.backup_export_jobs in access exclusive mode;
lock table public.backup_export_snapshot_rows in access exclusive mode;
lock table public.houses in access exclusive mode;
lock table public.household_users in access exclusive mode;

-- ============================================================================
-- 1. Strict Schema, Data, Dependency, Snapshot & RPC Preflight Assertions
-- ============================================================================
do $$
declare
  v_col_meta record;
  v_status_check_def text;
  v_status_check_validated boolean;
  v_fn_claim_user record;
  v_fn_claim_auth record;
  v_fn_release record;
  v_fn_snapshot record;
  v_fn_remove_cm record;
  v_jobs_owner oid;
  v_rows_owner oid;
  v_true_count bigint;
  v_dep_count bigint;
  v_other_proc_refs bigint;
  v_policy_refs bigint;
  v_view_refs bigint;
  v_trigger_refs bigint;
  v_unexpected_houses_key_rows bigint;
  v_unexpected_details_key_rows bigint;
  v_outside_houses_key_rows bigint;
  v_ration_no_json_rows bigint;
  v_job_count bigint;
  v_snapshot_row_count bigint;
  v_houses_snapshot_row_count bigint;
  v_houses_row_count bigint;
  v_household_users_count bigint;
  v_houses_summary text;
  v_col text;
  v_idx text;
begin
  -- Preflight 1: Target table public.houses exists with RLS enabled
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.houses'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Preflight failed: public.houses missing or RLS disabled';
  end if;

  -- Preflight 2: is_committee_managed exists as live NOT NULL scalar boolean DEFAULT false
  select
    a.attnum,
    a.atttypid,
    a.atttypmod,
    a.attndims,
    a.attnotnull,
    a.atthasdef,
    a.attidentity::text as attidentity,
    a.attgenerated::text as attgenerated,
    (
      select pg_catalog.pg_get_expr(ad.adbin, ad.adrelid)
        from pg_catalog.pg_attrdef as ad
       where ad.adrelid = a.attrelid
         and ad.adnum = a.attnum
    ) as default_expr
  into v_col_meta
  from pg_catalog.pg_attribute as a
 where a.attrelid = 'public.houses'::regclass
   and a.attname = 'is_committee_managed'
   and a.attnum > 0
   and not a.attisdropped;

  if not found then
    raise exception 'Preflight failed: expected live column public.houses.is_committee_managed was not found';
  end if;

  if v_col_meta.atttypid <> 'boolean'::regtype or
     v_col_meta.atttypmod <> -1 or
     v_col_meta.attndims <> 0 or
     v_col_meta.attnotnull is distinct from true or
     v_col_meta.atthasdef is distinct from true or
     coalesce(v_col_meta.attidentity, '') <> '' or
     coalesce(v_col_meta.attgenerated, '') <> '' or
     pg_catalog.btrim(coalesce(v_col_meta.default_expr, '')) <> 'false' then
    raise exception 'Preflight failed: public.houses.is_committee_managed does not match expected NOT NULL boolean DEFAULT false definition';
  end if;

  -- Preflight 3: Abort immediately if any is_committee_managed = true record exists
  select count(*)
    into v_true_count
    from public.houses
   where is_committee_managed is true;

  if v_true_count > 0 then
    raise exception 'Preflight failed: % record(s) in public.houses still have is_committee_managed = true; reconcile before dropping column', v_true_count;
  end if;

  -- Preflight 4: Preserved public.houses privileges, policies, constraints, indexes, and trigger
  if has_table_privilege('authenticated', 'public.houses', 'SELECT') or
     has_table_privilege('authenticated', 'public.houses', 'INSERT') or
     has_table_privilege('authenticated', 'public.houses', 'UPDATE') or
     has_table_privilege('authenticated', 'public.houses', 'DELETE') or
     has_table_privilege('anon', 'public.houses', 'SELECT') then
    raise exception 'Preflight failed: client roles have unexpected table-level privileges on public.houses';
  end if;

  foreach v_col in array array[
    'id', 'mahall_house_number', 'status', 'mahall_ward_number', 'locality'
  ] loop
    if not has_column_privilege('authenticated', 'public.houses', v_col, 'SELECT') then
      raise exception 'Preflight failed: authenticated lacks column SELECT on public.houses(%)', v_col;
    end if;
  end loop;

  if not exists (
    select 1
      from pg_catalog.pg_policy
     where polrelid = 'public.houses'::regclass
       and polname = 'houses_owner_select'
  ) then
    raise exception 'Preflight failed: RLS policy houses_owner_select missing on public.houses';
  end if;

  select pg_catalog.pg_get_constraintdef(c.oid), c.convalidated
    into v_status_check_def, v_status_check_validated
    from pg_catalog.pg_constraint as c
   where c.conrelid = 'public.houses'::regclass
     and c.conname = 'houses_status_check'
     and c.contype = 'c';

  if v_status_check_def is null or v_status_check_validated is distinct from true then
    raise exception 'Preflight failed: validated houses_status_check constraint missing on public.houses';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
     where c.conrelid = 'public.houses'::regclass
       and c.conname = 'houses_row_version_positive'
       and c.contype = 'c'
       and c.convalidated = true
  ) then
    raise exception 'Preflight failed: validated houses_row_version_positive constraint missing on public.houses';
  end if;

  foreach v_idx in array array[
    'idx_houses_canonical_house_number',
    'idx_houses_status_active',
    'idx_houses_mahall_number_status'
  ] loop
    if not exists (
      select 1
        from pg_catalog.pg_index as i
        join pg_catalog.pg_class as ic on ic.oid = i.indexrelid
        join pg_catalog.pg_namespace as n on n.oid = ic.relnamespace
       where i.indrelid = 'public.houses'::regclass
         and n.nspname = 'public'
         and ic.relname = v_idx
         and i.indisvalid = true
    ) then
      raise exception 'Preflight failed: valid index public.% missing on public.houses', v_idx;
    end if;
  end loop;

  if not exists (
    select 1
      from pg_catalog.pg_trigger
     where tgrelid = 'public.houses'::regclass
       and tgname = 'trg_z_houses_autosave_metadata'
       and not tgisinternal
  ) then
    raise exception 'Preflight failed: trigger trg_z_houses_autosave_metadata missing on public.houses';
  end if;

  -- Preflight 5: Backup snapshot tables, RLS, and validated ON DELETE CASCADE FK exist
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.backup_export_jobs'::regclass
       and relrowsecurity = true
  ) or not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.backup_export_snapshot_rows'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Preflight failed: backup snapshot tables missing or RLS disabled';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
      join pg_catalog.pg_attribute as src_col
        on src_col.attrelid = c.conrelid
       and src_col.attnum = c.conkey[1]
       and not src_col.attisdropped
      join pg_catalog.pg_attribute as ref_col
        on ref_col.attrelid = c.confrelid
       and ref_col.attnum = c.confkey[1]
       and not ref_col.attisdropped
     where c.conrelid = 'public.backup_export_snapshot_rows'::regclass
       and c.confrelid = 'public.backup_export_jobs'::regclass
       and c.contype = 'f'
       and c.convalidated = true
       and c.confdeltype = 'c'
       and pg_catalog.array_length(c.conkey, 1) = 1
       and pg_catalog.array_length(c.confkey, 1) = 1
       and src_col.attname = 'job_id'
       and ref_col.attname = 'id'
  ) then
    raise exception 'Preflight failed: validated ON DELETE CASCADE foreign key backup_export_snapshot_rows(job_id) -> backup_export_jobs(id) missing';
  end if;

  -- Preflight 5b: Verify household_users_user_id_fkey exists in expected ON DELETE CASCADE state
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.household_users'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Preflight failed: public.household_users missing or RLS disabled';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
      join pg_catalog.pg_attribute as src_col
        on src_col.attrelid = c.conrelid
       and src_col.attnum = c.conkey[1]
       and not src_col.attisdropped
      join pg_catalog.pg_attribute as ref_col
        on ref_col.attrelid = c.confrelid
       and ref_col.attnum = c.confkey[1]
       and not ref_col.attisdropped
     where c.conrelid = 'public.household_users'::regclass
       and c.confrelid = 'auth.users'::regclass
       and c.conname = 'household_users_user_id_fkey'
       and c.contype = 'f'
       and c.convalidated = true
       and c.confdeltype = 'c'
       and pg_catalog.array_length(c.conkey, 1) = 1
       and pg_catalog.array_length(c.confkey, 1) = 1
       and src_col.attname = 'user_id'
       and ref_col.attname = 'id'
  ) then
    raise exception 'Preflight failed: expected validated ON DELETE CASCADE constraint household_users_user_id_fkey missing';
  end if;

  if (
    select count(*)
      from pg_catalog.pg_constraint as c
     where c.conrelid = 'public.household_users'::regclass
       and c.confrelid = 'auth.users'::regclass
       and c.contype = 'f'
  ) <> 1 then
    raise exception 'Preflight failed: unexpected foreign key count between public.household_users and auth.users';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
      join pg_catalog.pg_attribute as src_col
        on src_col.attrelid = c.conrelid
       and src_col.attnum = c.conkey[1]
       and not src_col.attisdropped
      join pg_catalog.pg_attribute as ref_col
        on ref_col.attrelid = c.confrelid
       and ref_col.attnum = c.confkey[1]
       and not ref_col.attisdropped
     where c.conrelid = 'public.committee_members'::regclass
       and c.confrelid = 'auth.users'::regclass
       and c.contype = 'f'
       and c.convalidated = true
       and c.confdeltype = 'r'
       and pg_catalog.array_length(c.conkey, 1) = 1
       and pg_catalog.array_length(c.confkey, 1) = 1
       and src_col.attname = 'user_id'
       and ref_col.attname = 'id'
  ) then
    raise exception 'Preflight failed: validated ON DELETE RESTRICT foreign key on public.committee_members(user_id) missing';
  end if;

  -- Preflight 6: Verify all 4 target RPCs match their exact expected baselines
  -- 6a. claim_household_for_user(uuid, uuid, text, text, text, text, text)
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, r.rolname as owner_name,
    l.lanname as lang_name, p.prokind::text as prokind, p.proretset, p.prorettype,
    p.provolatile::text as provolatile, p.pronargs, p.proargnames, p.proargmodes,
    p.pronargdefaults, pg_catalog.pg_get_expr(p.proargdefaults, '0'::oid) as arg_defaults_expr,
    pg_catalog.pg_get_function_arguments(p.oid) as full_args, p.prosqlbody
  into v_fn_claim_user
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
  join pg_catalog.pg_roles as r on r.oid = p.proowner
 where p.oid = 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)'::regprocedure;

  if not found or
     v_fn_claim_user.prosrc is null or
     v_fn_claim_user.prosqlbody is not null or
     v_fn_claim_user.lang_name <> 'plpgsql' or
     v_fn_claim_user.prokind <> 'f' or
     v_fn_claim_user.proretset is distinct from false or
     v_fn_claim_user.prorettype <> 'jsonb'::regtype or
     v_fn_claim_user.provolatile <> 'v' or
     v_fn_claim_user.pronargs <> 7 or
     v_fn_claim_user.proargmodes is not null or
     v_fn_claim_user.proargnames is distinct from array[
       'p_operation_uuid', 'p_auth_user_id', 'p_phone_number', 'p_mahall_house_number',
       'p_house_name', 'p_head_name', 'p_contact_phone'
     ]::text[] or
     v_fn_claim_user.pronargdefaults <> 3 or
     coalesce(v_fn_claim_user.arg_defaults_expr, '') !~* '^NULL(::text)?,\s*NULL(::text)?,\s*NULL(::text)?$' or
     v_fn_claim_user.full_args !~* 'p_house_name text DEFAULT NULL(::text)?,\s*p_head_name text DEFAULT NULL(::text)?,\s*p_contact_phone text DEFAULT NULL(::text)?$' or
     v_fn_claim_user.prosecdef is distinct from true or
     v_fn_claim_user.proconfig is null or
     not (v_fn_claim_user.proconfig @> ARRAY['search_path=""']::text[]) or
     not pg_catalog.pg_has_role(v_fn_claim_user.proowner, 'MEMBER') or
     has_function_privilege('public', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     v_fn_claim_user.prosrc !~* '\yis_committee_managed\y' or
     v_fn_claim_user.prosrc ~* 'insert\s+into\s+public\.house_details' then
    raise exception 'Preflight failed: claim_household_for_user differs from expected baseline';
  end if;

  -- 6b. claim_household_for_authenticated_user(text, text, text, text, text, text, text)
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, r.rolname as owner_name,
    l.lanname as lang_name, p.prokind::text as prokind, p.proretset, p.prorettype,
    p.provolatile::text as provolatile, p.pronargs, p.proargnames, p.proargmodes,
    p.pronargdefaults, pg_catalog.pg_get_expr(p.proargdefaults, '0'::oid) as arg_defaults_expr,
    pg_catalog.pg_get_function_arguments(p.oid) as full_args, p.prosqlbody
  into v_fn_claim_auth
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
  join pg_catalog.pg_roles as r on r.oid = p.proowner
 where p.oid = 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)'::regprocedure;

  if not found or
     v_fn_claim_auth.prosrc is null or
     v_fn_claim_auth.prosqlbody is not null or
     v_fn_claim_auth.lang_name <> 'plpgsql' or
     v_fn_claim_auth.prokind <> 'f' or
     v_fn_claim_auth.proretset is distinct from false or
     v_fn_claim_auth.prorettype <> 'jsonb'::regtype or
     v_fn_claim_auth.provolatile <> 'v' or
     v_fn_claim_auth.pronargs <> 7 or
     v_fn_claim_auth.proargmodes is not null or
     v_fn_claim_auth.proargnames is distinct from array[
       'p_mahall_house_number', 'p_house_name', 'p_head_name', 'p_contact_phone',
       'p_whatsapp_number', 'p_mahall_ward_number', 'p_locality'
     ]::text[] or
     v_fn_claim_auth.pronargdefaults <> 3 or
     coalesce(v_fn_claim_auth.arg_defaults_expr, '') !~* '^NULL(::text)?,\s*NULL(::text)?,\s*NULL(::text)?$' or
     v_fn_claim_auth.full_args !~* 'p_whatsapp_number text DEFAULT NULL(::text)?,\s*p_mahall_ward_number text DEFAULT NULL(::text)?,\s*p_locality text DEFAULT NULL(::text)?$' or
     v_fn_claim_auth.prosecdef is distinct from true or
     v_fn_claim_auth.proconfig is null or
     not (v_fn_claim_auth.proconfig @> ARRAY['search_path=""']::text[]) or
     not pg_catalog.pg_has_role(v_fn_claim_auth.proowner, 'MEMBER') or
     has_function_privilege('public', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('service_role', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     not has_function_privilege('authenticated', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     v_fn_claim_auth.prosrc !~* '\yis_committee_managed\y' or
     v_fn_claim_auth.prosrc !~* 'from\s+public\.committee_members' then
    raise exception 'Preflight failed: claim_household_for_authenticated_user differs from expected baseline';
  end if;

  -- 6c. release_household_claim(uuid)
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, r.rolname as owner_name,
    l.lanname as lang_name, p.prokind::text as prokind, p.proretset, p.prorettype,
    p.provolatile::text as provolatile, p.pronargs, p.proargnames, p.proargmodes,
    p.pronargdefaults, p.prosqlbody
  into v_fn_release
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
  join pg_catalog.pg_roles as r on r.oid = p.proowner
 where p.oid = 'public.release_household_claim(uuid)'::regprocedure;

  if not found or
     v_fn_release.prosrc is null or
     v_fn_release.prosqlbody is not null or
     v_fn_release.lang_name <> 'plpgsql' or
     v_fn_release.prokind <> 'f' or
     v_fn_release.proretset is distinct from false or
     v_fn_release.prorettype <> 'jsonb'::regtype or
     v_fn_release.provolatile <> 'v' or
     v_fn_release.pronargs <> 1 or
     v_fn_release.proargmodes is not null or
     v_fn_release.proargnames is distinct from array['p_target_house_id']::text[] or
     v_fn_release.pronargdefaults <> 0 or
     v_fn_release.prosecdef is distinct from true or
     v_fn_release.proconfig is null or
     not (v_fn_release.proconfig @> ARRAY['search_path=""']::text[]) or
     not pg_catalog.pg_has_role(v_fn_release.proowner, 'MEMBER') or
     has_function_privilege('public', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.release_household_claim(uuid)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.release_household_claim(uuid)', 'EXECUTE') or
     v_fn_release.prosrc !~* '\yis_committee_managed\y' then
    raise exception 'Preflight failed: release_household_claim differs from expected baseline';
  end if;

  -- 6d. create_backup_export_snapshot(uuid, integer) (post-20261130150000 baseline)
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, r.rolname as owner_name,
    l.lanname as lang_name, p.prokind::text as prokind, p.proretset, p.prorettype,
    p.provolatile::text as provolatile, p.pronargs, p.proargnames, p.proargmodes,
    p.pronargdefaults, pg_catalog.pg_get_expr(p.proargdefaults, '0'::oid) as arg_defaults_expr,
    pg_catalog.pg_get_function_arguments(p.oid) as full_args, p.prosqlbody
  into v_fn_snapshot
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
  join pg_catalog.pg_roles as r on r.oid = p.proowner
 where p.oid = 'public.create_backup_export_snapshot(uuid, integer)'::regprocedure;

  select c.relowner
    into v_jobs_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.backup_export_jobs'::regclass;

  select c.relowner
    into v_rows_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.backup_export_snapshot_rows'::regclass;

  if not found or
     v_fn_snapshot.prosrc is null or
     v_fn_snapshot.prosqlbody is not null or
     v_fn_snapshot.lang_name <> 'plpgsql' or
     v_fn_snapshot.prokind <> 'f' or
     v_fn_snapshot.proretset is distinct from false or
     v_fn_snapshot.prorettype <> 'jsonb'::regtype or
     v_fn_snapshot.provolatile <> 'v' or
     v_fn_snapshot.pronargs <> 2 or
     v_fn_snapshot.proargmodes is not null or
     v_fn_snapshot.proargnames is distinct from array['p_requesting_user_id', 'p_ttl_minutes']::text[] or
     v_fn_snapshot.pronargdefaults <> 1 or
     pg_catalog.btrim(coalesce(v_fn_snapshot.arg_defaults_expr, '')) <> '30' or
     v_fn_snapshot.full_args !~ '^p_requesting_user_id uuid,\s*p_ttl_minutes integer DEFAULT 30$' or
     v_fn_snapshot.prosecdef is distinct from true or
     v_fn_snapshot.proconfig is null or
     not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_snapshot.proowner <> v_jobs_owner or
     v_fn_snapshot.proowner <> v_rows_owner or
     v_fn_snapshot.owner_name in ('anon', 'authenticated', 'authenticator', 'service_role') or
     not pg_catalog.pg_has_role(v_fn_snapshot.proowner, 'MEMBER') or
     has_function_privilege('public', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('anon', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     v_fn_snapshot.prosrc ~* '\yration_card_no\y' or
     v_fn_snapshot.prosrc !~* '''is_committee_managed'',\s*h\.is_committee_managed,' or
     v_fn_snapshot.prosrc !~* '''ration_card_type'',\s*hd\.ration_card_type,' or
     v_fn_snapshot.prosrc ~* '\yh\.pin\y' or
     v_fn_snapshot.prosrc ~* '\yauth\.users\y' then
    raise exception 'Preflight failed: create_backup_export_snapshot differs from post-20261130150000 baseline';
  end if;

  -- 6e. remove_committee_member_safely(uuid, uuid)
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, l.lanname as lang_name,
    p.prokind::text as prokind, p.proretset, p.prorettype, p.provolatile::text as provolatile,
    p.pronargs, p.proargnames, p.proargmodes, p.pronargdefaults, p.prosqlbody
  into v_fn_remove_cm
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.remove_committee_member_safely(uuid, uuid)'::regprocedure;

  if not found or
     v_fn_remove_cm.prosrc is null or
     v_fn_remove_cm.prosqlbody is not null or
     v_fn_remove_cm.lang_name <> 'plpgsql' or
     v_fn_remove_cm.prokind <> 'f' or
     v_fn_remove_cm.proretset is distinct from false or
     v_fn_remove_cm.prorettype <> 'jsonb'::regtype or
     v_fn_remove_cm.provolatile <> 'v' or
     v_fn_remove_cm.pronargs <> 2 or
     v_fn_remove_cm.proargmodes is not null or
     v_fn_remove_cm.proargnames is distinct from array['p_caller_id', 'p_target_id']::text[] or
     v_fn_remove_cm.pronargdefaults <> 0 or
     v_fn_remove_cm.prosecdef is distinct from true or
     v_fn_remove_cm.proconfig is null or
     not (v_fn_remove_cm.proconfig @> ARRAY['search_path=""']::text[]) or
     not pg_catalog.pg_has_role(v_fn_remove_cm.proowner, 'MEMBER') or
     has_function_privilege('public', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     v_fn_remove_cm.prosrc !~* 'pg_advisory_xact_lock\(\s*771902\s*,\s*1\s*\)' then
    raise exception 'Preflight failed: remove_committee_member_safely differs from expected baseline';
  end if;

  -- 6f. link_existing_user_as_committee_member(text, text) must not unexpectedly pre-exist
  if to_regprocedure('public.link_existing_user_as_committee_member(text, text)') is not null then
    raise exception 'Preflight failed: public.link_existing_user_as_committee_member(text, text) already exists unexpectedly';
  end if;

  -- 6g. claim_registration_auth_cleanup(uuid, integer) must not unexpectedly pre-exist
  if to_regprocedure('public.claim_registration_auth_cleanup(uuid, integer)') is not null then
    raise exception 'Preflight failed: public.claim_registration_auth_cleanup(uuid, integer) already exists unexpectedly';
  end if;

  -- Preflight 7: Validate existing backup_export_snapshot_rows JSON keys
  select count(*)
    into v_unexpected_houses_key_rows
    from public.backup_export_snapshot_rows as r
   where r.table_name = 'houses'
     and exists (
       select 1
         from pg_catalog.jsonb_object_keys(r.row_data) as k(key_name)
        where k.key_name <> all (
          array[
            'id',
            'mahall_house_number',
            'phone_number',
            'is_approved',
            'status',
            'is_committee_managed',
            'claimed_at',
            'mahall_ward_number',
            'locality',
            'created_at'
          ]
        )
     );

  if v_unexpected_houses_key_rows > 0 then
    raise exception 'Preflight failed: % houses snapshot row(s) contain unexpected JSON keys', v_unexpected_houses_key_rows;
  end if;

  select count(*)
    into v_unexpected_details_key_rows
    from public.backup_export_snapshot_rows as r
   where r.table_name = 'house_details'
     and exists (
       select 1
         from pg_catalog.jsonb_object_keys(r.row_data) as k(key_name)
        where k.key_name <> all (
          array[
            'id',
            'house_id',
            'mahall_house_number',
            'head_name',
            'father_name',
            'father_alive',
            'house_name',
            'mahall_ward_number',
            'locality',
            'phone_number',
            'whatsapp_number',
            'house_type',
            'ration_card_type',
            'created_at'
          ]
        )
     );

  if v_unexpected_details_key_rows > 0 then
    raise exception 'Preflight failed: % house_details snapshot row(s) contain unexpected JSON keys', v_unexpected_details_key_rows;
  end if;

  select count(*)
    into v_outside_houses_key_rows
    from public.backup_export_snapshot_rows as r
   where r.table_name is distinct from 'houses'
     and r.row_data ? 'is_committee_managed';

  if v_outside_houses_key_rows > 0 then
    raise exception 'Preflight failed: % snapshot row(s) outside houses unexpectedly contain is_committee_managed', v_outside_houses_key_rows;
  end if;

  select count(*)
    into v_ration_no_json_rows
    from public.backup_export_snapshot_rows as r
   where r.row_data ? 'ration_card_no';

  if v_ration_no_json_rows > 0 then
    raise exception 'Preflight failed: % snapshot row(s) still contain ration_card_no', v_ration_no_json_rows;
  end if;

  -- Preflight 8: No unexpected catalog/function/policy/view/trigger dependencies on is_committee_managed
  -- Ignore only the column's own pg_attrdef default auto-dependency, which DROP COLUMN removes cleanly.
  select count(*)
    into v_dep_count
    from pg_catalog.pg_depend as d
   where d.refclassid = 'pg_catalog.pg_class'::regclass
     and d.refobjid = 'public.houses'::regclass
     and d.refobjsubid = v_col_meta.attnum
     and not (
       d.classid = 'pg_catalog.pg_attrdef'::regclass
       and d.deptype = 'a'
     );

  if v_dep_count > 0 then
    raise exception 'Preflight failed: % unexpected catalog dependency object(s) exist on public.houses.is_committee_managed', v_dep_count;
  end if;

  select count(*)
    into v_other_proc_refs
    from pg_catalog.pg_proc as p
    join pg_catalog.pg_namespace as n on n.oid = p.pronamespace
   where n.nspname not in ('pg_catalog', 'information_schema')
     and p.prokind in ('f', 'p', 'w')
     and p.oid not in (
       'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)'::regprocedure,
       'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)'::regprocedure,
       'public.release_household_claim(uuid)'::regprocedure,
       'public.create_backup_export_snapshot(uuid, integer)'::regprocedure
     )
     and (
       coalesce(p.prosrc, '') ~* '\yis_committee_managed\y'
       or (
         p.prosqlbody is not null
         and pg_catalog.pg_get_functiondef(p.oid) ~* '\yis_committee_managed\y'
       )
     );

  if v_other_proc_refs > 0 then
    raise exception 'Preflight failed: % other database function(s) reference is_committee_managed', v_other_proc_refs;
  end if;

  select count(*)
    into v_policy_refs
    from pg_catalog.pg_policies
   where coalesce(qual, '') ~* '\yis_committee_managed\y'
      or coalesce(with_check, '') ~* '\yis_committee_managed\y';

  if v_policy_refs > 0 then
    raise exception 'Preflight failed: % RLS policy(ies) reference is_committee_managed', v_policy_refs;
  end if;

  select count(*)
    into v_view_refs
    from pg_catalog.pg_class as c
    join pg_catalog.pg_namespace as n on n.oid = c.relnamespace
   where n.nspname not in ('pg_catalog', 'information_schema')
     and c.relkind in ('v', 'm')
     and pg_catalog.pg_get_viewdef(c.oid, true) ~* '\yis_committee_managed\y';

  if v_view_refs > 0 then
    raise exception 'Preflight failed: % view(s) reference is_committee_managed', v_view_refs;
  end if;

  select count(*)
    into v_trigger_refs
    from pg_catalog.pg_trigger as t
   where not t.tgisinternal
     and pg_catalog.pg_get_triggerdef(t.oid, true) ~* '\yis_committee_managed\y';

  if v_trigger_refs > 0 then
    raise exception 'Preflight failed: % trigger(s) reference is_committee_managed', v_trigger_refs;
  end if;

  -- Record baseline counts, owners, constraints, and data summary for postcondition checks
  select count(*) into v_job_count from public.backup_export_jobs;
  select count(*) into v_snapshot_row_count from public.backup_export_snapshot_rows;
  select count(*)
    into v_houses_snapshot_row_count
    from public.backup_export_snapshot_rows
   where table_name = 'houses';
  select count(*) into v_houses_row_count from public.houses;
  select count(*) into v_household_users_count from public.household_users;
  select pg_catalog.jsonb_build_object(
    'total', count(*),
    'unclaimed', count(*) filter (where status = 'unclaimed'),
    'draft', count(*) filter (where status = 'draft'),
    'pending', count(*) filter (where status = 'pending'),
    'approved', count(*) filter (where status = 'approved'),
    'archived', count(*) filter (where status = 'archived'),
    'with_phone', count(*) filter (where phone_number is not null)
  )::text
    into v_houses_summary
    from public.houses;

  perform pg_catalog.set_config('mahall_migration.pre_job_count', v_job_count::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_snapshot_row_count', v_snapshot_row_count::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_houses_snapshot_row_count', v_houses_snapshot_row_count::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_houses_row_count', v_houses_row_count::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_household_users_count', v_household_users_count::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_houses_summary', v_houses_summary, true);
  perform pg_catalog.set_config('mahall_migration.pre_status_check_def', v_status_check_def, true);
  perform pg_catalog.set_config('mahall_migration.pre_claim_user_owner', v_fn_claim_user.proowner::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_claim_auth_owner', v_fn_claim_auth.proowner::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_release_owner', v_fn_release.proowner::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_snapshot_owner', v_fn_snapshot.proowner::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_remove_cm_owner', v_fn_remove_cm.proowner::text, true);
end $$;

-- ============================================================================
-- 2a. Replace public.claim_household_for_user(...) without is_committee_managed
-- ============================================================================
create or replace function public.claim_household_for_user(
  p_operation_uuid uuid,
  p_auth_user_id uuid,
  p_phone_number text,
  p_mahall_house_number text,
  p_house_name text default null,
  p_head_name text default null,
  p_contact_phone text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_op record;
  v_house record;
  v_clean_phone text;
  v_clean_house_number text;
  v_house_lock bigint;
begin
  -- 1. Validate mandatory registration inputs
  if p_operation_uuid is null or p_auth_user_id is null or p_phone_number is null or
     p_mahall_house_number is null then
    raise exception 'Missing required parameters for claim_household_for_user';
  end if;

  v_clean_phone := trim(p_phone_number);
  if v_clean_phone !~ '^[6-9][0-9]{9}$' then
    raise exception 'Invalid phone number format';
  end if;

  -- Canonical normalization: trim and uppercase
  v_clean_house_number := upper(trim(p_mahall_house_number));
  if length(v_clean_house_number) = 0 then
    raise exception 'Mahall house number cannot be empty';
  end if;

  -- 2. Acquire per-user identity lock FIRST (global order: 771903 -> operation row -> 2102 -> houses)
  perform pg_catalog.pg_advisory_xact_lock(771903, pg_catalog.hashtext(p_auth_user_id::text));

  -- 3. Lock and verify the registration operation row
  select *
    into v_op
    from public.household_registration_operations
   where operation_uuid = p_operation_uuid
     for update;

  if not found then
    raise exception 'Registration operation not found: %', p_operation_uuid;
  end if;

  if v_op.status <> 'auth_created' then
    raise exception 'Registration operation invalid state: expected auth_created, got %', v_op.status;
  end if;

  if v_op.auth_user_id <> p_auth_user_id or v_op.phone_number <> v_clean_phone or upper(trim(v_op.mahall_house_number)) <> v_clean_house_number then
    raise exception 'Registration operation parameters do not match operation record';
  end if;

  -- 4. Acquire transaction-level advisory lock on canonical house number
  --    Namespace 2102 for normalized official Mahall house identity to prevent race conditions
  v_house_lock := (2102::bigint << 32) | (pg_catalog.hashtext('house:' || v_clean_house_number)::bigint & 4294967295::bigint);
  perform pg_catalog.pg_advisory_xact_lock(v_house_lock);

  -- 5. Auto-provision official house record if not already present
  --    Uses ON CONFLICT on the canonical unique expression index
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

  -- 6. Lock and verify the target house row using canonical expression lookup
  select id, mahall_house_number, status, phone_number, mahall_ward_number, locality
    into v_house
    from public.houses
   where upper(trim(mahall_house_number)) = v_clean_house_number
     for update;

  if not found then
    raise exception 'Official house not found for Mahall house number: %', v_clean_house_number;
  end if;

  if v_house.status <> 'unclaimed' then
    raise exception 'House is not in unclaimed state';
  end if;

  if v_house.phone_number is not null then
    raise exception 'House already has an associated phone number';
  end if;

  -- 7. Verify no household mapping or pre-existing resident data exists for this house or user
  if exists (select 1 from public.household_users where house_id = v_house.id) then
    raise exception 'House is already mapped to a user';
  end if;

  if exists (select 1 from public.household_users where user_id = p_auth_user_id) then
    raise exception 'User is already mapped to a house';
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

  -- 8. Enforce global phone uniqueness across identities and houses
  if exists (select 1 from public.user_phone_identities where phone_number = v_clean_phone and user_id <> p_auth_user_id) then
    raise exception 'Mobile number is already registered to another account';
  end if;

  if exists (select 1 from public.houses where phone_number = v_clean_phone and id <> v_house.id) then
    raise exception 'Mobile number is already associated with another house';
  end if;

  -- 9. Insert or update user_phone_identities
  insert into public.user_phone_identities (user_id, phone_number, updated_at)
  values (p_auth_user_id, v_clean_phone, now())
  on conflict (user_id) do update
    set phone_number = excluded.phone_number,
        updated_at = now();

  -- 10. Update public.houses to initial DRAFT state (not pending!)
  --    Note: mahall_house_number, mahall_ward_number, and locality are preserved!
  update public.houses
     set phone_number = v_clean_phone,
         status = 'draft',
         is_approved = false,
         claimed_at = now()
   where id = v_house.id;

  -- 11. Insert household_users mapping
  insert into public.household_users (user_id, house_id)
  values (p_auth_user_id, v_house.id);

  -- (Note: Household details creation is deferred until the resident completes the form post-login)

  -- 12. Update operation status to completed
  update public.household_registration_operations
     set status = 'completed',
         house_id = v_house.id,
         updated_at = now()
   where operation_uuid = p_operation_uuid;

  return jsonb_build_object(
    'success', true,
    'house_id', v_house.id,
    'mahall_house_number', v_house.mahall_house_number,
    'status', 'draft'
  );
end;
$$;

revoke all on function public.claim_household_for_user(uuid, uuid, text, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.claim_household_for_user(uuid, uuid, text, text, text, text, text)
  to service_role;

-- ============================================================================
-- 2b. Replace public.claim_household_for_authenticated_user(...) without is_committee_managed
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
  --    Reuses existing rules from migration 20261105233000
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
  -- Preserve non-null official metadata and reject conflicting supplied values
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
        ('4', 'Punarppa'),
        ('4', 'Naranath'),
        ('4', 'porunnunparambu'),
        ('4', 'Blockpadi'),
        ('4', 'palliayal'),
        ('4', 'Thottathodi Kadavu'),
        ('4', 'Kallayi mukk'),
        ('4', 'pallipadi'),
        ('4', 'Kodumbally')
    ) as auth_map(ward, locality)
   where auth_map.ward = v_final_ward
     and lower(trim(auth_map.locality)) = lower(trim(v_final_locality))
   limit 1;

  if v_canonical_ward is null or v_canonical_locality is null then
    raise exception 'Invalid ward/locality combination: Ward "%", Locality "%" is not recognized by the Mahall Committee',
      v_final_ward, v_final_locality;
  end if;

  -- Use canonical locality name for new/missing locality assignment, while preserving official values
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
  --     Phone identity separation: contact phone is stored here, login phone is untouched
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
-- 2c. Replace public.release_household_claim(uuid) without is_committee_managed
-- ============================================================================
create or replace function public.release_household_claim(
  p_target_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_house record;
  v_initial_house_number text;
  v_clean_house_number text;
  v_house_lock bigint;
  v_initial_user_id uuid;
  v_user_id uuid;
  v_is_staff boolean := false;
begin
  if p_target_house_id is null then
    raise exception 'Missing target_house_id';
  end if;

  -- 1. Unlocked pre-lookup to determine lock keys in strict global acquisition order:
  --    per-user identity lock -> canonical house advisory lock -> target house row lock
  select mahall_house_number
    into v_initial_house_number
    from public.houses
   where id = p_target_house_id;

  if not found then
    raise exception 'Target house not found: %', p_target_house_id
      using errcode = 'P0002';
  end if;

  v_clean_house_number := upper(pg_catalog.btrim(coalesce(v_initial_house_number, '')));

  select user_id
    into v_initial_user_id
    from public.household_users
   where house_id = p_target_house_id;

  -- 2. Acquire per-user identity lock (771903) BEFORE house locks
  if v_initial_user_id is not null then
    perform pg_catalog.pg_advisory_xact_lock(771903, pg_catalog.hashtext(v_initial_user_id::text));
  end if;

  -- 3. Acquire canonical house advisory lock (2102) BEFORE houses row lock
  if length(v_clean_house_number) > 0 then
    v_house_lock := (2102::bigint << 32) | (pg_catalog.hashtext('house:' || v_clean_house_number)::bigint & 4294967295::bigint);
    perform pg_catalog.pg_advisory_xact_lock(v_house_lock);
  end if;

  -- 4. Lock the target house row
  select id, mahall_house_number, status, phone_number, mahall_ward_number, locality
    into v_house
    from public.houses
   where id = p_target_house_id
     for update;

  if not found then
    raise exception 'Target house not found: %', p_target_house_id
      using errcode = 'P0002';
  end if;

  if upper(pg_catalog.btrim(coalesce(v_house.mahall_house_number, ''))) <> v_clean_house_number then
    raise exception 'Canonical house number changed concurrently for target house %; please retry.', p_target_house_id
      using errcode = '40001';
  end if;

  -- 5. Re-read mapped Auth UUID while holding house locks
  select user_id
    into v_user_id
    from public.household_users
   where house_id = p_target_house_id;

  --    If household_users was newly claimed or reassigned concurrently while acquiring locks,
  --    never block on 771903 while holding house locks; try non-blocking or abort with 40001.
  if v_user_id is not null and (v_initial_user_id is null or v_user_id <> v_initial_user_id) then
    if not pg_catalog.pg_try_advisory_xact_lock(771903, pg_catalog.hashtext(v_user_id::text)) then
      raise exception 'Household user mapping changed concurrently for target house %; please retry.', p_target_house_id
        using errcode = '40001';
    end if;
  end if;

  -- 6. Check if this user identity also has a staff role (checked under 771903 lock)
  if v_user_id is not null then
    select exists (
      select 1
        from public.committee_members
       where user_id = v_user_id
    ) into v_is_staff;
  end if;

  -- 7. Remove household application data (approvals locked in deterministic ID order first)
  perform 1 from public.approvals where house_id = p_target_house_id order by id for update;
  delete from public.approvals where house_id = p_target_house_id;
  delete from public.members where house_id = p_target_house_id;
  delete from public.house_details where house_id = p_target_house_id;
  delete from public.household_users where house_id = p_target_house_id;
  delete from public.household_registration_operations where house_id = p_target_house_id;

  -- 8. If this is a household-only user (not staff), remove phone identity mapping
  --    and record pending cleanup for Auth reconciliation
  if v_user_id is not null and not v_is_staff then
    delete from public.user_phone_identities where user_id = v_user_id;

    insert into public.pending_auth_cleanups (
      auth_user_id,
      house_id,
      reason,
      status
    )
    values (
      v_user_id,
      p_target_house_id,
      'household_removal',
      'pending'
    );
  end if;

  -- 9. Reset public.houses to unclaimed official record
  -- Preserves mahall_house_number, mahall_ward_number, and locality!
  update public.houses
     set status = 'unclaimed',
         is_approved = false,
         phone_number = null,
         claimed_at = null
   where id = p_target_house_id;

  return jsonb_build_object(
    'success', true,
    'house_id', p_target_house_id,
    'mahall_house_number', v_house.mahall_house_number,
    'auth_user_id', v_user_id,
    'is_staff', v_is_staff,
    'should_delete_auth_user', (v_user_id is not null and not v_is_staff)
  );
end;
$$;

revoke all on function public.release_household_claim(uuid)
  from public, anon, authenticated;
grant execute on function public.release_household_claim(uuid)
  to service_role;

-- ============================================================================
-- 2d. Replace public.create_backup_export_snapshot(uuid, integer)
--     Removes is_committee_managed from src_houses while preserving removal of
--     ration_card_no, preservation of ration_card_type, SECURITY DEFINER,
--     empty search_path, TTL, MVCC consistency, return shape, and ownership.
-- ============================================================================
create or replace function public.create_backup_export_snapshot(
  p_requesting_user_id uuid,
  p_ttl_minutes integer default 30
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller record;
  v_ttl_minutes integer;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_job_id uuid;
  v_cnt_houses bigint := 0;
  v_cnt_house_details bigint := 0;
  v_cnt_members bigint := 0;
  v_cnt_household_users bigint := 0;
  v_cnt_approvals bigint := 0;
  v_expected_counts jsonb;
begin
  if p_requesting_user_id is null then
    raise exception 'Requesting user ID is required'
      using errcode = '22023';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_caller
    from public.committee_members as cm
   where cm.user_id = p_requesting_user_id
   limit 1;

  if not found or coalesce(v_caller.is_active, false) is false or
     v_caller.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active admin or committee membership required for backup export'
      using errcode = '42501';
  end if;

  v_ttl_minutes := greatest(5, least(coalesce(p_ttl_minutes, 30), 60));
  v_now := pg_catalog.clock_timestamp();
  v_expires_at := v_now + pg_catalog.make_interval(mins => v_ttl_minutes);

  -- Clean up any abandoned or expired snapshots first
  delete from public.backup_export_jobs
   where expires_at <= v_now
      or status in ('completed', 'aborted');

  insert into public.backup_export_jobs (
    requested_by_user_id,
    requested_by_committee_id,
    requested_by_role,
    status,
    snapshot_at,
    expires_at,
    expected_counts
  )
  values (
    p_requesting_user_id,
    v_caller.id,
    v_caller.role,
    'active',
    v_now,
    v_expires_at,
    '{}'::jsonb
  )
  returning id into v_job_id;

  -- Single SQL statement reading all five source tables under one MVCC statement snapshot
  with
    src_houses as (
      select
        pg_catalog.row_number() over (order by h.created_at asc nulls last, h.id asc) as seq,
        h.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', h.id,
          'mahall_house_number', h.mahall_house_number,
          'phone_number', h.phone_number,
          'is_approved', h.is_approved,
          'status', h.status,
          'claimed_at', h.claimed_at,
          'mahall_ward_number', h.mahall_ward_number,
          'locality', h.locality,
          'created_at', h.created_at
        ) as row_data
      from public.houses as h
    ),
    src_house_details as (
      select
        pg_catalog.row_number() over (order by hd.created_at asc nulls last, hd.id asc) as seq,
        hd.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', hd.id,
          'house_id', hd.house_id,
          'mahall_house_number', hd.mahall_house_number,
          'head_name', hd.head_name,
          'father_name', hd.father_name,
          'father_alive', hd.father_alive,
          'house_name', hd.house_name,
          'mahall_ward_number', hd.mahall_ward_number,
          'locality', hd.locality,
          'phone_number', hd.phone_number,
          'whatsapp_number', hd.whatsapp_number,
          'house_type', hd.house_type,
          'ration_card_type', hd.ration_card_type,
          'created_at', hd.created_at
        ) as row_data
      from public.house_details as hd
    ),
    src_members as (
      select
        pg_catalog.row_number() over (order by m.created_at asc nulls last, m.id asc) as seq,
        m.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', m.id,
          'house_id', m.house_id,
          'full_name', m.full_name,
          'gender', m.gender,
          'date_of_birth', m.date_of_birth,
          'age', m.age,
          'relation', m.relation,
          'marital_status', m.marital_status,
          'education', m.education,
          'occupation', m.occupation,
          'madrasa_education', m.madrasa_education,
          'disease', m.disease,
          'is_bedridden', m.is_bedridden,
          'has_cancer', m.has_cancer,
          'has_kidney_disease', m.has_kidney_disease,
          'has_serious_illness', m.has_serious_illness,
          'has_disability_over_40_percent', m.has_disability_over_40_percent,
          'has_other_health_condition', m.has_other_health_condition,
          'other_health_condition_details', m.other_health_condition_details,
          'is_orphan_under_18', m.is_orphan_under_18,
          'blood_group', m.blood_group,
          'interested_in_blood_donation', m.interested_in_blood_donation,
          'remarks', m.remarks,
          'created_at', m.created_at
        ) as row_data
      from public.members as m
    ),
    src_household_users as (
      select
        pg_catalog.row_number() over (order by hu.created_at asc nulls last, hu.id asc) as seq,
        hu.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', hu.id,
          'user_id', hu.user_id,
          'house_id', hu.house_id,
          'created_at', hu.created_at
        ) as row_data
      from public.household_users as hu
    ),
    src_approvals as (
      select
        pg_catalog.row_number() over (order by a.created_at asc nulls last, a.id asc) as seq,
        a.id as row_id,
        pg_catalog.jsonb_build_object(
          'id', a.id,
          'house_id', a.house_id,
          'approved_by', a.approved_by,
          'approver_name', a.approver_name,
          'approver_role', a.approver_role,
          'status', a.status,
          'remark', a.remark,
          'created_at', a.created_at
        ) as row_data
      from public.approvals as a
    ),
    all_snapshot_rows as (
      select 'houses'::text as table_name, seq, row_id, row_data from src_houses
      union all
      select 'house_details'::text as table_name, seq, row_id, row_data from src_house_details
      union all
      select 'members'::text as table_name, seq, row_id, row_data from src_members
      union all
      select 'household_users'::text as table_name, seq, row_id, row_data from src_household_users
      union all
      select 'approvals'::text as table_name, seq, row_id, row_data from src_approvals
    ),
    inserted_snapshot_rows as (
      insert into public.backup_export_snapshot_rows (
        job_id,
        table_name,
        seq,
        row_id,
        row_data
      )
      select
        v_job_id,
        table_name,
        seq,
        row_id,
        row_data
      from all_snapshot_rows
      returning table_name
    )
  select
    count(*) filter (where table_name = 'houses')::bigint,
    count(*) filter (where table_name = 'house_details')::bigint,
    count(*) filter (where table_name = 'members')::bigint,
    count(*) filter (where table_name = 'household_users')::bigint,
    count(*) filter (where table_name = 'approvals')::bigint
  into
    v_cnt_houses,
    v_cnt_house_details,
    v_cnt_members,
    v_cnt_household_users,
    v_cnt_approvals
  from inserted_snapshot_rows;

  v_expected_counts := pg_catalog.jsonb_build_object(
    'houses', coalesce(v_cnt_houses, 0),
    'house_details', coalesce(v_cnt_house_details, 0),
    'members', coalesce(v_cnt_members, 0),
    'household_users', coalesce(v_cnt_household_users, 0),
    'approvals', coalesce(v_cnt_approvals, 0)
  );

  update public.backup_export_jobs
     set expected_counts = v_expected_counts
   where id = v_job_id;

  return pg_catalog.jsonb_build_object(
    'job_id', v_job_id,
    'requested_by_user_id', p_requesting_user_id,
    'requested_by_role', v_caller.role,
    'snapshot_at', v_now,
    'expires_at', v_expires_at,
    'expected_counts', v_expected_counts
  );
end;
$$;

revoke all on function public.create_backup_export_snapshot(uuid, integer)
  from public, anon, authenticated;
grant execute on function public.create_backup_export_snapshot(uuid, integer)
  to service_role;

-- ============================================================================
-- 2e. Update public.remove_committee_member_safely(uuid, uuid)
--     Acquires per-user lock 771903 after (771902, 1) and target lock so
--     dual-role household + committee removal cannot race into orphaned state.
-- ============================================================================
create or replace function public.remove_committee_member_safely(
  p_caller_id uuid,
  p_target_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller record;
  v_target record;
  v_has_household boolean := false;
  v_affected_approvals integer := 0;
begin
  -- 1. Validate mandatory inputs
  if p_caller_id is null or p_target_id is null then
    raise exception 'Missing required caller or target identifier'
      using errcode = 'P0001';
  end if;

  -- 2. Acquire transaction advisory lock (consistent namespace 771902)
  perform pg_catalog.pg_advisory_xact_lock(771902, 1);

  -- 3. Verify authenticated caller permissions
  select id, role, is_active
    into v_caller
    from public.committee_members
   where id = p_caller_id
     for share;

  if not found then
    raise exception 'Caller committee account not found'
      using errcode = 'P0002';
  end if;

  if v_caller.is_active is distinct from true then
    raise exception 'Caller committee account is inactive'
      using errcode = '42501';
  end if;

  if v_caller.role not in ('admin', 'committee') then
    raise exception 'Caller is not authorized to remove committee accounts'
      using errcode = '42501';
  end if;

  -- 4. Self-removal protection
  if p_caller_id = p_target_id then
    raise exception 'Self-removal is not permitted. Another administrator or committee member must remove this account.'
      using errcode = 'P0003';
  end if;

  -- 5. Lock and verify target account (no dependency on is_active)
  select id, user_id, role, name
    into v_target
    from public.committee_members
   where id = p_target_id
     for update;

  if not found then
    raise exception 'Target committee account not found'
      using errcode = 'P0004';
  end if;

  -- 6. Admin protection
  if v_target.role = 'admin' then
    raise exception 'Admin accounts cannot be removed'
      using errcode = 'P0005';
  end if;

  -- 7. Phone-sync pending-operation safety assertion
  if exists (
    select 1
      from public.committee_member_phone_sync_operations
     where member_id = p_target_id::text
  ) then
    raise exception 'Cannot remove committee member with pending phone synchronization operation'
      using errcode = 'P0006';
  end if;

  -- 7b. Serialize per-user identity transitions against concurrent household release/claim
  perform pg_catalog.pg_advisory_xact_lock(771903, pg_catalog.hashtext(v_target.user_id::text));

  -- 8. Detect shared household identity
  select exists (
    select 1
      from public.household_users
     where user_id = v_target.user_id
  ) into v_has_household;

  -- 9. Lock approvals rows in deterministic ID order, snapshot historical attribution, and decouple foreign key
  perform 1 from public.approvals where approved_by = v_target.id order by id for update;
  update public.approvals a
     set approver_name = coalesce(a.approver_name, v_target.name),
         approver_role = coalesce(a.approver_role, v_target.role),
         approved_by = null
   where a.approved_by = v_target.id;
  get diagnostics v_affected_approvals = row_count;

  -- 10. Delete committee member record
  delete from public.committee_members
   where id = p_target_id;

  -- 11. Atomic pending Auth cleanup insertion for Committee-only accounts
  -- Note: user_phone_identities is NOT deleted here; it cascades upon Auth deletion
  if not v_has_household then
    insert into public.pending_auth_cleanups (
      auth_user_id,
      committee_member_id,
      reason,
      status
    ) values (
      v_target.user_id,
      p_target_id,
      'committee_removal',
      'pending'
    );
  end if;

  -- 12. Return minimal operational metadata (no sensitive personal data)
  return pg_catalog.jsonb_build_object(
    'target_id', v_target.id,
    'target_user_id', v_target.user_id,
    'has_household_account', v_has_household,
    'should_delete_auth_user', not v_has_household,
    'affected_approvals', v_affected_approvals
  );
end;
$$;

revoke all on function public.remove_committee_member_safely(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.remove_committee_member_safely(uuid, uuid)
  to service_role;

-- ============================================================================
-- 2f. Add public.link_existing_user_as_committee_member(text, text)
--     Atomically links an existing household Auth user as a Committee member
--     under per-user advisory lock 771903, preventing concurrent household
--     removal from deleting user_phone_identities after staff linking.
-- ============================================================================
create or replace function public.link_existing_user_as_committee_member(
  p_phone_number text,
  p_name text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_clean_phone text;
  v_clean_name text;
  v_identity record;
  v_household_user record;
  v_new_member record;
begin
  v_clean_phone := trim(coalesce(p_phone_number, ''));
  if v_clean_phone !~ '^[6-9][0-9]{9}$' then
    raise exception 'Invalid phone number. Provide a valid 10-digit Indian mobile number.'
      using errcode = 'P0001';
  end if;

  v_clean_name := trim(coalesce(p_name, ''));
  if length(v_clean_name) = 0 then
    raise exception '''name'' is required'
      using errcode = 'P0001';
  end if;

  -- 1. Resolve Auth user_id from user_phone_identities by phone number
  select user_id, phone_number
    into v_identity
    from public.user_phone_identities
   where phone_number = v_clean_phone;

  if not found or v_identity.user_id is null then
    raise exception 'Phone identity not found for existing account'
      using errcode = 'P0002';
  end if;

  -- 2. Acquire per-user transaction advisory lock (771903) before validation/insert
  perform pg_catalog.pg_advisory_xact_lock(771903, pg_catalog.hashtext(v_identity.user_id::text));

  -- 3. Re-read and lock user_phone_identities after acquiring the lock
  select user_id, phone_number
    into v_identity
    from public.user_phone_identities
   where user_id = v_identity.user_id
     and phone_number = v_clean_phone
     for share;

  if not found then
    raise exception 'Phone identity no longer exists for this account'
      using errcode = 'P0002';
  end if;

  -- 4. Verify household_users mapping still exists
  select id, house_id
    into v_household_user
    from public.household_users
   where user_id = v_identity.user_id
     for share;

  if not found then
    raise exception 'An existing user identity exists for this phone number, but no associated household relationship was found.'
      using errcode = 'P0003';
  end if;

  -- 5. Verify no duplicate Committee member exists by user_id or phone_number
  if exists (
    select 1
      from public.committee_members
     where user_id = v_identity.user_id
  ) then
    raise exception 'This user is already registered as a committee member.'
      using errcode = '23505';
  end if;

  if exists (
    select 1
      from public.committee_members
     where phone_number = v_clean_phone
  ) then
    raise exception 'A committee member with this phone number already exists.'
      using errcode = '23505';
  end if;

  -- 6. Insert Committee member atomically within the locked transaction
  insert into public.committee_members (
    name,
    phone_number,
    role,
    is_active,
    user_id
  )
  values (
    v_clean_name,
    v_clean_phone,
    'committee',
    true,
    v_identity.user_id
  )
  returning id, name, phone_number, role, is_active, created_at
  into v_new_member;

  return pg_catalog.jsonb_build_object(
    'id', v_new_member.id,
    'name', v_new_member.name,
    'phone_number', v_new_member.phone_number,
    'role', v_new_member.role,
    'is_active', v_new_member.is_active,
    'created_at', v_new_member.created_at
  );
end;
$$;

revoke all on function public.link_existing_user_as_committee_member(text, text)
  from public, anon, authenticated;
grant execute on function public.link_existing_user_as_committee_member(text, text)
  to service_role;

-- ============================================================================
-- 2g. Add public.claim_registration_auth_cleanup(uuid, integer)
--     Atomically claims a pending/failed/expired 'claim_compensation' Auth cleanup
--     job by job ID with lease fencing and per-user 771903 shared-identity checks.
-- ============================================================================
create or replace function public.claim_registration_auth_cleanup(
  p_cleanup_job_id uuid,
  p_lease_seconds integer default 60
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
  v_lease_seconds integer;
  v_has_household boolean := false;
  v_has_committee boolean := false;
  v_has_phone_identity boolean := false;
  v_has_completed_reg boolean := false;
begin
  if p_cleanup_job_id is null then
    raise exception 'Missing required cleanup_job_id'
      using errcode = 'P0001';
  end if;

  v_lease_seconds := greatest(coalesce(p_lease_seconds, 60), 10);

  -- 1. Unlocked pre-lookup to resolve target auth_user_id before acquiring 771903
  select id, auth_user_id, reason, status
    into v_job
    from public.pending_auth_cleanups
   where id = p_cleanup_job_id;

  if not found then
    return pg_catalog.jsonb_build_object(
      'claimed', false,
      'already_completed', false,
      'not_found', true,
      'message', 'Cleanup job not found'
    );
  end if;

  if v_job.reason <> 'claim_compensation' then
    raise exception 'Cleanup job is not a registration compensation job'
      using errcode = 'P0001';
  end if;

  if v_job.auth_user_id is null then
    raise exception 'Cleanup job is missing target Auth identity'
      using errcode = 'P0001';
  end if;

  -- 2. Serialize against concurrent household claim/release or committee linking
  perform pg_catalog.pg_advisory_xact_lock(771903, pg_catalog.hashtext(v_job.auth_user_id::text));

  -- 3. Lock and claim unfinished claim_compensation job with lease recovery
  select id, auth_user_id, house_id, reason, status, attempts, last_attempt_at
    into v_job
    from public.pending_auth_cleanups
   where id = p_cleanup_job_id
     and reason = 'claim_compensation'
     and (
       status in ('pending', 'failed')
       or (
         status = 'processing'
         and (
           last_attempt_at is null
           or last_attempt_at < (pg_catalog.now() - (v_lease_seconds || ' seconds')::interval)
         )
       )
     )
   for update skip locked;

  if not found then
    if exists (
      select 1
        from public.pending_auth_cleanups
       where id = p_cleanup_job_id
         and reason = 'claim_compensation'
         and status = 'completed'
    ) then
      return pg_catalog.jsonb_build_object(
        'claimed', false,
        'already_completed', true,
        'message', 'Registration Auth cleanup already completed'
      );
    end if;

    return pg_catalog.jsonb_build_object(
      'claimed', false,
      'already_completed', false,
      'message', 'Auth cleanup is actively processing or no claimable job exists.'
    );
  end if;

  -- 4. Verify shared-identity protection and registration compensation justification
  select exists (
    select 1 from public.household_users where user_id = v_job.auth_user_id
  ) into v_has_household;

  select exists (
    select 1 from public.committee_members where user_id = v_job.auth_user_id
  ) into v_has_committee;

  select exists (
    select 1 from public.user_phone_identities where user_id = v_job.auth_user_id
  ) into v_has_phone_identity;

  select exists (
    select 1
      from public.household_registration_operations
     where auth_user_id = v_job.auth_user_id
       and (
         status = 'completed'
         or house_id is not null
       )
  ) into v_has_completed_reg;

  if v_has_household or v_has_committee or v_has_phone_identity or v_has_completed_reg then
    update public.pending_auth_cleanups
       set status = 'completed',
           attempts = v_job.attempts + 1,
           last_attempt_at = pg_catalog.now(),
           error_message = 'skipped_protected_identity',
           updated_at = pg_catalog.now()
     where id = v_job.id;

    return pg_catalog.jsonb_build_object(
      'claimed', false,
      'already_completed', false,
      'protected', true,
      'has_household_account', v_has_household,
      'has_committee_member', v_has_committee,
      'has_phone_identity', v_has_phone_identity,
      'has_completed_registration', v_has_completed_reg,
      'job_id', v_job.id,
      'attempts', v_job.attempts + 1,
      'message', 'Registration Auth cleanup skipped to protect an active or linked account.'
    );
  end if;

  -- 5. Atomically claim job by transitioning status to 'processing'
  update public.pending_auth_cleanups
     set status = 'processing',
         attempts = v_job.attempts + 1,
         last_attempt_at = pg_catalog.now(),
         updated_at = pg_catalog.now()
   where id = v_job.id;

  return pg_catalog.jsonb_build_object(
    'claimed', true,
    'already_completed', false,
    'protected', false,
    'job_id', v_job.id,
    'house_id', v_job.house_id,
    'auth_user_id', v_job.auth_user_id,
    'attempts', v_job.attempts + 1
  );
end;
$$;

revoke all on function public.claim_registration_auth_cleanup(uuid, integer)
  from public, anon, authenticated;
grant execute on function public.claim_registration_auth_cleanup(uuid, integer)
  to service_role;

-- ============================================================================
-- 3. Remove is_committee_managed from Existing houses Snapshot JSON Rows Only
--    Preserves all backup_export_jobs rows, expected_counts, other tables,
--    and all remaining keys in houses snapshot rows.
-- ============================================================================
update public.backup_export_snapshot_rows
   set row_data = row_data - 'is_committee_managed'
 where table_name = 'houses'
   and row_data ? 'is_committee_managed';

-- ============================================================================
-- 4. Drop public.houses.is_committee_managed Using RESTRICT (Never CASCADE)
-- ============================================================================
alter table public.houses
  drop column is_committee_managed restrict;

-- ============================================================================
-- 4b. Replace household_users_user_id_fkey With ON DELETE RESTRICT
--     Prevents Auth deletion from ever cascade-deleting household_users mappings
--     on shared household/staff identities.
-- ============================================================================
alter table public.household_users
  drop constraint household_users_user_id_fkey restrict;

alter table public.household_users
  add constraint household_users_user_id_fkey
  foreign key (user_id)
  references auth.users (id)
  on delete restrict;

-- ============================================================================
-- 5. Post-Migration Verification Assertions
-- ============================================================================
do $$
declare
  v_col text;
  v_idx text;
  v_status_check_def text;
  v_status_check_validated boolean;
  v_fn_claim_user record;
  v_fn_claim_auth record;
  v_fn_release record;
  v_fn_snapshot record;
  v_fn_remove_cm record;
  v_fn_link_cm record;
  v_fn_claim_reg record;
  v_houses_row_count bigint;
  v_household_users_count bigint;
  v_houses_summary text;
  v_remaining_cm_json_rows bigint;
  v_remaining_rcn_json_rows bigint;
  v_job_count bigint;
  v_snapshot_row_count bigint;
  v_houses_snapshot_row_count bigint;
begin
  -- Postcheck 1: is_committee_managed is completely gone from public.houses
  if exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.houses'::regclass
       and a.attname = 'is_committee_managed'
       and a.attnum > 0
       and not a.attisdropped
  ) or exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'houses'
       and column_name = 'is_committee_managed'
  ) then
    raise exception 'Postcondition failed: public.houses.is_committee_managed still exists';
  end if;

  -- Postcheck 2: Preserved public.houses schema, RLS, constraints, indexes, triggers, privileges, and data
  foreach v_col in array array[
    'id', 'mahall_house_number', 'phone_number', 'pin', 'status', 'is_approved',
    'claimed_at', 'mahall_ward_number', 'locality', 'created_at', 'updated_at', 'row_version'
  ] loop
    if not exists (
      select 1
        from pg_catalog.pg_attribute as a
       where a.attrelid = 'public.houses'::regclass
         and a.attname = v_col
         and a.attnum > 0
         and not a.attisdropped
    ) then
      raise exception 'Postcondition failed: preserved column public.houses.% is missing', v_col;
    end if;
  end loop;

  if has_table_privilege('authenticated', 'public.houses', 'SELECT') or
     has_table_privilege('authenticated', 'public.houses', 'INSERT') or
     has_table_privilege('authenticated', 'public.houses', 'UPDATE') or
     has_table_privilege('authenticated', 'public.houses', 'DELETE') or
     has_table_privilege('anon', 'public.houses', 'SELECT') then
    raise exception 'Postcondition failed: client roles gained unexpected table-level privileges on public.houses';
  end if;

  foreach v_col in array array[
    'id', 'mahall_house_number', 'status', 'mahall_ward_number', 'locality'
  ] loop
    if not has_column_privilege('authenticated', 'public.houses', v_col, 'SELECT') then
      raise exception 'Postcondition failed: authenticated lost SELECT on public.houses(%)', v_col;
    end if;
  end loop;

  if not exists (
    select 1
      from pg_catalog.pg_policy
     where polrelid = 'public.houses'::regclass
       and polname = 'houses_owner_select'
  ) then
    raise exception 'Postcondition failed: houses_owner_select RLS policy missing on public.houses';
  end if;

  select pg_catalog.pg_get_constraintdef(c.oid), c.convalidated
    into v_status_check_def, v_status_check_validated
    from pg_catalog.pg_constraint as c
   where c.conrelid = 'public.houses'::regclass
     and c.conname = 'houses_status_check'
     and c.contype = 'c';

  if v_status_check_def is distinct from pg_catalog.current_setting('mahall_migration.pre_status_check_def') or
     v_status_check_validated is distinct from true then
    raise exception 'Postcondition failed: houses_status_check constraint drifted';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
     where c.conrelid = 'public.houses'::regclass
       and c.conname = 'houses_row_version_positive'
       and c.contype = 'c'
       and c.convalidated = true
  ) then
    raise exception 'Postcondition failed: houses_row_version_positive constraint missing or invalid';
  end if;

  foreach v_idx in array array[
    'idx_houses_canonical_house_number',
    'idx_houses_status_active',
    'idx_houses_mahall_number_status'
  ] loop
    if not exists (
      select 1
        from pg_catalog.pg_index as i
        join pg_catalog.pg_class as ic on ic.oid = i.indexrelid
        join pg_catalog.pg_namespace as n on n.oid = ic.relnamespace
       where i.indrelid = 'public.houses'::regclass
         and n.nspname = 'public'
         and ic.relname = v_idx
         and i.indisvalid = true
    ) then
      raise exception 'Postcondition failed: index public.% missing or invalid', v_idx;
    end if;
  end loop;

  if not exists (
    select 1
      from pg_catalog.pg_trigger
     where tgrelid = 'public.houses'::regclass
       and tgname = 'trg_z_houses_autosave_metadata'
       and not tgisinternal
  ) then
    raise exception 'Postcondition failed: trigger trg_z_houses_autosave_metadata missing on public.houses';
  end if;

  select count(*) into v_houses_row_count from public.houses;
  select count(*) into v_household_users_count from public.household_users;
  select pg_catalog.jsonb_build_object(
    'total', count(*),
    'unclaimed', count(*) filter (where status = 'unclaimed'),
    'draft', count(*) filter (where status = 'draft'),
    'pending', count(*) filter (where status = 'pending'),
    'approved', count(*) filter (where status = 'approved'),
    'archived', count(*) filter (where status = 'archived'),
    'with_phone', count(*) filter (where phone_number is not null)
  )::text
    into v_houses_summary
    from public.houses;

  if v_houses_row_count <> pg_catalog.current_setting('mahall_migration.pre_houses_row_count')::bigint or
     v_household_users_count <> pg_catalog.current_setting('mahall_migration.pre_household_users_count')::bigint or
     v_houses_summary <> pg_catalog.current_setting('mahall_migration.pre_houses_summary') then
    raise exception 'Postcondition failed: public.houses or public.household_users records changed unexpectedly';
  end if;

  -- Postcheck 2b: household_users_user_id_fkey is validated ON DELETE RESTRICT and no CASCADE FK to auth.users remains
  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
      join pg_catalog.pg_attribute as src_col
        on src_col.attrelid = c.conrelid
       and src_col.attnum = c.conkey[1]
       and not src_col.attisdropped
      join pg_catalog.pg_attribute as ref_col
        on ref_col.attrelid = c.confrelid
       and ref_col.attnum = c.confkey[1]
       and not ref_col.attisdropped
     where c.conrelid = 'public.household_users'::regclass
       and c.confrelid = 'auth.users'::regclass
       and c.conname = 'household_users_user_id_fkey'
       and c.contype = 'f'
       and c.convalidated = true
       and c.confdeltype = 'r'
       and pg_catalog.array_length(c.conkey, 1) = 1
       and pg_catalog.array_length(c.confkey, 1) = 1
       and src_col.attname = 'user_id'
       and ref_col.attname = 'id'
  ) then
    raise exception 'Postcondition failed: household_users_user_id_fkey is not validated ON DELETE RESTRICT';
  end if;

  if (
    select count(*)
      from pg_catalog.pg_constraint as c
     where c.conrelid = 'public.household_users'::regclass
       and c.confrelid = 'auth.users'::regclass
       and c.contype = 'f'
  ) <> 1 or exists (
    select 1
      from pg_catalog.pg_constraint as c
     where c.conrelid = 'public.household_users'::regclass
       and c.confrelid = 'auth.users'::regclass
       and c.contype = 'f'
       and c.confdeltype = 'c'
  ) then
    raise exception 'Postcondition failed: household_users -> auth.users FK configuration drifted';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
      join pg_catalog.pg_attribute as src_col
        on src_col.attrelid = c.conrelid
       and src_col.attnum = c.conkey[1]
       and not src_col.attisdropped
      join pg_catalog.pg_attribute as ref_col
        on ref_col.attrelid = c.confrelid
       and ref_col.attnum = c.confkey[1]
       and not ref_col.attisdropped
     where c.conrelid = 'public.household_users'::regclass
       and c.confrelid = 'public.houses'::regclass
       and c.conname = 'household_users_house_id_fkey'
       and c.contype = 'f'
       and c.convalidated = true
       and c.confdeltype = 'c'
       and pg_catalog.array_length(c.conkey, 1) = 1
       and pg_catalog.array_length(c.confkey, 1) = 1
       and src_col.attname = 'house_id'
       and ref_col.attname = 'id'
  ) or not exists (
    select 1
      from pg_catalog.pg_constraint as c
      join pg_catalog.pg_attribute as src_col
        on src_col.attrelid = c.conrelid
       and src_col.attnum = c.conkey[1]
       and not src_col.attisdropped
      join pg_catalog.pg_attribute as ref_col
        on ref_col.attrelid = c.confrelid
       and ref_col.attnum = c.confkey[1]
       and not ref_col.attisdropped
     where c.conrelid = 'public.committee_members'::regclass
       and c.confrelid = 'auth.users'::regclass
       and c.contype = 'f'
       and c.convalidated = true
       and c.confdeltype = 'r'
       and pg_catalog.array_length(c.conkey, 1) = 1
       and pg_catalog.array_length(c.confkey, 1) = 1
       and src_col.attname = 'user_id'
       and ref_col.attname = 'id'
  ) then
    raise exception 'Postcondition failed: sibling FK constraints on household_users(house_id) or committee_members(user_id) drifted';
  end if;

  -- Postcheck 3: Prior Ration Card Number removal & Ration Card Type preservation remain intact
  if exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.house_details'::regclass
       and a.attname = 'ration_card_no'
       and a.attnum > 0
       and not a.attisdropped
  ) or not exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.house_details'::regclass
       and a.attname = 'ration_card_type'
       and a.attnum > 0
       and not a.attisdropped
       and a.atttypid = 'text'::regtype
  ) or not exists (
    select 1
      from pg_catalog.pg_constraint as c
     where c.conrelid = 'public.house_details'::regclass
       and c.conname = 'ration_card_type_check'
       and c.contype = 'c'
       and c.convalidated = true
  ) then
    raise exception 'Postcondition failed: house_details ration_card_no/ration_card_type state drifted';
  end if;

  -- Postcheck 4: All 4 RPCs preserve exact signature, security, owners, privileges, and clean bodies
  -- 4a. claim_household_for_user
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, l.lanname as lang_name,
    p.prokind::text as prokind, p.proretset, p.prorettype, p.provolatile::text as provolatile,
    p.pronargs, p.proargnames, p.proargmodes, p.pronargdefaults, p.prosqlbody
  into v_fn_claim_user
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)'::regprocedure;

  if not found or
     v_fn_claim_user.prosrc is null or
     v_fn_claim_user.prosqlbody is not null or
     v_fn_claim_user.lang_name <> 'plpgsql' or
     v_fn_claim_user.prokind <> 'f' or
     v_fn_claim_user.proretset is distinct from false or
     v_fn_claim_user.prorettype <> 'jsonb'::regtype or
     v_fn_claim_user.provolatile <> 'v' or
     v_fn_claim_user.pronargs <> 7 or
     v_fn_claim_user.proargmodes is not null or
     v_fn_claim_user.proargnames is distinct from array[
       'p_operation_uuid', 'p_auth_user_id', 'p_phone_number', 'p_mahall_house_number',
       'p_house_name', 'p_head_name', 'p_contact_phone'
     ]::text[] or
     v_fn_claim_user.pronargdefaults <> 3 or
     v_fn_claim_user.prosecdef is distinct from true or
     v_fn_claim_user.proconfig is null or
     not (v_fn_claim_user.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_claim_user.proowner::text <> pg_catalog.current_setting('mahall_migration.pre_claim_user_owner') or
     has_function_privilege('public', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.claim_household_for_user(uuid, uuid, text, text, text, text, text)', 'EXECUTE') or
     v_fn_claim_user.prosrc ~* '\yis_committee_managed\y' then
    raise exception 'Postcondition failed: claim_household_for_user verification failed';
  end if;

  -- Fixed MD5 of the reviewed claim_household_for_user body, with CRLF/CR normalized to LF.
  -- Recompute and update this literal only for an intentional, reviewed body change.
  -- This is a source-drift regression check, not a security boundary against hash collisions.
  if pg_catalog.md5(
       pg_catalog.replace(
         pg_catalog.replace(
           v_fn_claim_user.prosrc,
           pg_catalog.chr(13) || pg_catalog.chr(10),
           pg_catalog.chr(10)
         ),
         pg_catalog.chr(13),
         pg_catalog.chr(10)
       )
     ) <> 'ea841c3688d5a774dd9397e72d4786dc' then
    raise exception 'Postcondition failed: claim_household_for_user source fingerprint mismatch';
  end if;

  -- 4b. claim_household_for_authenticated_user
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, l.lanname as lang_name,
    p.prokind::text as prokind, p.proretset, p.prorettype, p.provolatile::text as provolatile,
    p.pronargs, p.proargnames, p.proargmodes, p.pronargdefaults, p.prosqlbody
  into v_fn_claim_auth
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)'::regprocedure;

  if not found or
     v_fn_claim_auth.prosrc is null or
     v_fn_claim_auth.prosqlbody is not null or
     v_fn_claim_auth.lang_name <> 'plpgsql' or
     v_fn_claim_auth.prokind <> 'f' or
     v_fn_claim_auth.proretset is distinct from false or
     v_fn_claim_auth.prorettype <> 'jsonb'::regtype or
     v_fn_claim_auth.provolatile <> 'v' or
     v_fn_claim_auth.pronargs <> 7 or
     v_fn_claim_auth.proargmodes is not null or
     v_fn_claim_auth.proargnames is distinct from array[
       'p_mahall_house_number', 'p_house_name', 'p_head_name', 'p_contact_phone',
       'p_whatsapp_number', 'p_mahall_ward_number', 'p_locality'
     ]::text[] or
     v_fn_claim_auth.pronargdefaults <> 3 or
     v_fn_claim_auth.prosecdef is distinct from true or
     v_fn_claim_auth.proconfig is null or
     not (v_fn_claim_auth.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_claim_auth.proowner::text <> pg_catalog.current_setting('mahall_migration.pre_claim_auth_owner') or
     has_function_privilege('public', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     has_function_privilege('service_role', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     not has_function_privilege('authenticated', 'public.claim_household_for_authenticated_user(text, text, text, text, text, text, text)', 'EXECUTE') or
     v_fn_claim_auth.prosrc ~* '\yis_committee_managed\y' or
     v_fn_claim_auth.prosrc !~* 'pg_advisory_xact_lock\(\s*771903' then
    raise exception 'Postcondition failed: claim_household_for_authenticated_user verification failed';
  end if;

  -- 4c. release_household_claim
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, l.lanname as lang_name,
    p.prokind::text as prokind, p.proretset, p.prorettype, p.provolatile::text as provolatile,
    p.pronargs, p.proargnames, p.proargmodes, p.pronargdefaults, p.prosqlbody
  into v_fn_release
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.release_household_claim(uuid)'::regprocedure;

  if not found or
     v_fn_release.prosrc is null or
     v_fn_release.prosqlbody is not null or
     v_fn_release.lang_name <> 'plpgsql' or
     v_fn_release.prokind <> 'f' or
     v_fn_release.proretset is distinct from false or
     v_fn_release.prorettype <> 'jsonb'::regtype or
     v_fn_release.provolatile <> 'v' or
     v_fn_release.pronargs <> 1 or
     v_fn_release.proargmodes is not null or
     v_fn_release.proargnames is distinct from array['p_target_house_id']::text[] or
     v_fn_release.pronargdefaults <> 0 or
     v_fn_release.prosecdef is distinct from true or
     v_fn_release.proconfig is null or
     not (v_fn_release.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_release.proowner::text <> pg_catalog.current_setting('mahall_migration.pre_release_owner') or
     has_function_privilege('public', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.release_household_claim(uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.release_household_claim(uuid)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.release_household_claim(uuid)', 'EXECUTE') or
     v_fn_release.prosrc ~* '\yis_committee_managed\y' or
     v_fn_release.prosrc !~* 'pg_advisory_xact_lock\(\s*771903' or
     v_fn_release.prosrc !~* '2102::bigint\s*<<\s*32' or
     v_fn_release.prosrc !~* 'pg_try_advisory_xact_lock\(\s*771903' or
     pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'pg_advisory_xact_lock(771903') = 0 or
     pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'pg_advisory_xact_lock(v_house_lock)') = 0 or
     pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'for update') = 0 or
     pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'pg_advisory_xact_lock(771903') >=
       pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'pg_advisory_xact_lock(v_house_lock)') or
     pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'pg_advisory_xact_lock(v_house_lock)') >=
       pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'for update') or
     (
       select count(*)
         from pg_catalog.regexp_matches(v_fn_release.prosrc, 'target house not found', 'gi')
     ) <> 2 or
     (
       select count(*)
         from pg_catalog.regexp_matches(
           v_fn_release.prosrc,
           'target house not found:[^;]+using\s+errcode\s*=\s*''P0002''',
           'gi'
         )
     ) <> 2 or
     pg_catalog.substr(
       v_fn_release.prosrc,
       1,
       pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'pg_advisory_xact_lock(771903')
     ) !~* 'target house not found:[^;]+using\s+errcode\s*=\s*''P0002''' or
     pg_catalog.substr(
       v_fn_release.prosrc,
       pg_catalog.strpos(pg_catalog.lower(v_fn_release.prosrc), 'for update')
     ) !~* 'target house not found:[^;]+using\s+errcode\s*=\s*''P0002''' then
    raise exception 'Postcondition failed: release_household_claim verification failed';
  end if;

  -- 4d. create_backup_export_snapshot
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, l.lanname as lang_name,
    p.prokind::text as prokind, p.proretset, p.prorettype, p.provolatile::text as provolatile,
    p.pronargs, p.proargnames, p.proargmodes, p.pronargdefaults, p.prosqlbody
  into v_fn_snapshot
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.create_backup_export_snapshot(uuid, integer)'::regprocedure;

  if not found or
     v_fn_snapshot.prosrc is null or
     v_fn_snapshot.prosqlbody is not null or
     v_fn_snapshot.lang_name <> 'plpgsql' or
     v_fn_snapshot.prokind <> 'f' or
     v_fn_snapshot.proretset is distinct from false or
     v_fn_snapshot.prorettype <> 'jsonb'::regtype or
     v_fn_snapshot.provolatile <> 'v' or
     v_fn_snapshot.pronargs <> 2 or
     v_fn_snapshot.proargmodes is not null or
     v_fn_snapshot.proargnames is distinct from array['p_requesting_user_id', 'p_ttl_minutes']::text[] or
     v_fn_snapshot.pronargdefaults <> 1 or
     v_fn_snapshot.prosecdef is distinct from true or
     v_fn_snapshot.proconfig is null or
     not (v_fn_snapshot.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_snapshot.proowner::text <> pg_catalog.current_setting('mahall_migration.pre_snapshot_owner') or
     has_function_privilege('public', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('anon', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     v_fn_snapshot.prosrc ~* '\yis_committee_managed\y' or
     v_fn_snapshot.prosrc ~* '\yration_card_no\y' or
     v_fn_snapshot.prosrc !~ '''ration_card_type'',\s*hd\.ration_card_type,' or
     v_fn_snapshot.prosrc ~* '\yh\.pin\y' or
     v_fn_snapshot.prosrc ~* '\yauth\.users\y' then
    raise exception 'Postcondition failed: create_backup_export_snapshot verification failed';
  end if;

  -- 4e. remove_committee_member_safely
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, l.lanname as lang_name,
    p.prokind::text as prokind, p.proretset, p.prorettype, p.provolatile::text as provolatile,
    p.pronargs, p.proargnames, p.proargmodes, p.pronargdefaults, p.prosqlbody
  into v_fn_remove_cm
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.remove_committee_member_safely(uuid, uuid)'::regprocedure;

  if not found or
     v_fn_remove_cm.prosrc is null or
     v_fn_remove_cm.prosqlbody is not null or
     v_fn_remove_cm.lang_name <> 'plpgsql' or
     v_fn_remove_cm.prokind <> 'f' or
     v_fn_remove_cm.proretset is distinct from false or
     v_fn_remove_cm.prorettype <> 'jsonb'::regtype or
     v_fn_remove_cm.provolatile <> 'v' or
     v_fn_remove_cm.pronargs <> 2 or
     v_fn_remove_cm.proargmodes is not null or
     v_fn_remove_cm.proargnames is distinct from array['p_caller_id', 'p_target_id']::text[] or
     v_fn_remove_cm.pronargdefaults <> 0 or
     v_fn_remove_cm.prosecdef is distinct from true or
     v_fn_remove_cm.proconfig is null or
     not (v_fn_remove_cm.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_remove_cm.proowner::text <> pg_catalog.current_setting('mahall_migration.pre_remove_cm_owner') or
     has_function_privilege('public', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.remove_committee_member_safely(uuid, uuid)', 'EXECUTE') or
     v_fn_remove_cm.prosrc !~* 'pg_advisory_xact_lock\(\s*771902\s*,\s*1\s*\)' or
     v_fn_remove_cm.prosrc !~* 'pg_advisory_xact_lock\(\s*771903' or
     v_fn_remove_cm.prosrc !~* 'select\s+id\s*,\s*role\s*,\s*is_active\s+into\s+v_caller\s+from\s+public\.committee_members\s+where\s+id\s*=\s*p_caller_id\s+for\s+share\s*;' or
     v_fn_remove_cm.prosrc !~* 'if\s+v_caller\.is_active\s+is\s+distinct\s+from\s+true\s+then\s+raise\s+exception\s+''[^'']+''\s+using\s+errcode\s*=\s*''42501''\s*;\s*end\s+if\s*;' or
     v_fn_remove_cm.prosrc !~* 'if\s+v_caller\.role\s+not\s+in\s*\(\s*''admin''\s*,\s*''committee''\s*\)\s+then\s+raise\s+exception\s+''[^'']+''\s+using\s+errcode\s*=\s*''42501''\s*;\s*end\s+if\s*;' or
     v_fn_remove_cm.prosrc !~* 'select\s+id\s*,\s*user_id\s*,\s*role\s*,\s*name\s+into\s+v_target\s+from\s+public\.committee_members\s+where\s+id\s*=\s*p_target_id\s+for\s+update\s*;' or
     pg_catalog.strpos(pg_catalog.lower(v_fn_remove_cm.prosrc), 'caller committee account not found') = 0 or
     pg_catalog.strpos(pg_catalog.lower(v_fn_remove_cm.prosrc), 'v_caller.is_active is distinct from true') = 0 or
     pg_catalog.strpos(pg_catalog.lower(v_fn_remove_cm.prosrc), 'into v_target') = 0 or
     pg_catalog.strpos(pg_catalog.lower(v_fn_remove_cm.prosrc), 'caller committee account not found') >=
       pg_catalog.strpos(pg_catalog.lower(v_fn_remove_cm.prosrc), 'v_caller.is_active is distinct from true') or
     pg_catalog.strpos(pg_catalog.lower(v_fn_remove_cm.prosrc), 'v_caller.is_active is distinct from true') >=
       pg_catalog.strpos(pg_catalog.lower(v_fn_remove_cm.prosrc), 'into v_target') then
    raise exception 'Postcondition failed: remove_committee_member_safely verification failed';
  end if;

  -- 4f. link_existing_user_as_committee_member
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, l.lanname as lang_name,
    p.prokind::text as prokind, p.proretset, p.prorettype, p.provolatile::text as provolatile,
    p.pronargs, p.proargnames, p.proargmodes, p.pronargdefaults, p.prosqlbody
  into v_fn_link_cm
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.link_existing_user_as_committee_member(text, text)'::regprocedure;

  if not found or
     v_fn_link_cm.prosrc is null or
     v_fn_link_cm.prosqlbody is not null or
     v_fn_link_cm.lang_name <> 'plpgsql' or
     v_fn_link_cm.prokind <> 'f' or
     v_fn_link_cm.proretset is distinct from false or
     v_fn_link_cm.prorettype <> 'jsonb'::regtype or
     v_fn_link_cm.provolatile <> 'v' or
     v_fn_link_cm.pronargs <> 2 or
     v_fn_link_cm.proargmodes is not null or
     v_fn_link_cm.proargnames is distinct from array['p_phone_number', 'p_name']::text[] or
     v_fn_link_cm.pronargdefaults <> 0 or
     v_fn_link_cm.prosecdef is distinct from true or
     v_fn_link_cm.proconfig is null or
     not (v_fn_link_cm.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_link_cm.proowner::text <> pg_catalog.current_setting('mahall_migration.pre_remove_cm_owner') or
     has_function_privilege('public', 'public.link_existing_user_as_committee_member(text, text)', 'EXECUTE') or
     has_function_privilege('anon', 'public.link_existing_user_as_committee_member(text, text)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.link_existing_user_as_committee_member(text, text)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.link_existing_user_as_committee_member(text, text)', 'EXECUTE') or
     v_fn_link_cm.prosrc !~* 'pg_advisory_xact_lock\(\s*771903' then
    raise exception 'Postcondition failed: link_existing_user_as_committee_member verification failed';
  end if;

  -- 4g. claim_registration_auth_cleanup
  select
    p.prosrc, p.prosecdef, p.proconfig, p.proowner, l.lanname as lang_name,
    p.prokind::text as prokind, p.proretset, p.prorettype, p.provolatile::text as provolatile,
    p.pronargs, p.proargnames, p.proargmodes, p.pronargdefaults, p.prosqlbody
  into v_fn_claim_reg
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.claim_registration_auth_cleanup(uuid, integer)'::regprocedure;

  if not found or
     v_fn_claim_reg.prosrc is null or
     v_fn_claim_reg.prosqlbody is not null or
     v_fn_claim_reg.lang_name <> 'plpgsql' or
     v_fn_claim_reg.prokind <> 'f' or
     v_fn_claim_reg.proretset is distinct from false or
     v_fn_claim_reg.prorettype <> 'jsonb'::regtype or
     v_fn_claim_reg.provolatile <> 'v' or
     v_fn_claim_reg.pronargs <> 2 or
     v_fn_claim_reg.proargmodes is not null or
     v_fn_claim_reg.proargnames is distinct from array['p_cleanup_job_id', 'p_lease_seconds']::text[] or
     v_fn_claim_reg.pronargdefaults <> 1 or
     v_fn_claim_reg.prosecdef is distinct from true or
     v_fn_claim_reg.proconfig is null or
     not (v_fn_claim_reg.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_claim_reg.proowner::text <> pg_catalog.current_setting('mahall_migration.pre_remove_cm_owner') or
     has_function_privilege('public', 'public.claim_registration_auth_cleanup(uuid, integer)', 'EXECUTE') or
     has_function_privilege('anon', 'public.claim_registration_auth_cleanup(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.claim_registration_auth_cleanup(uuid, integer)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.claim_registration_auth_cleanup(uuid, integer)', 'EXECUTE') or
     v_fn_claim_reg.prosrc !~* 'pg_advisory_xact_lock\(\s*771903' or
     v_fn_claim_reg.prosrc !~* 'for\s+update\s+skip\s+locked' or
     v_fn_claim_reg.prosrc !~* 'claim_compensation' or
     v_fn_claim_reg.prosrc !~* 'public\.household_users' or
     v_fn_claim_reg.prosrc !~* 'public\.committee_members' or
     v_fn_claim_reg.prosrc !~* 'public\.household_registration_operations' then
    raise exception 'Postcondition failed: claim_registration_auth_cleanup verification failed';
  end if;

  -- Postcheck 5: Global snapshot JSON cleanup, preserved counts, and validated ON DELETE CASCADE FK
  select count(*)
    into v_remaining_cm_json_rows
    from public.backup_export_snapshot_rows
   where row_data ? 'is_committee_managed';

  if v_remaining_cm_json_rows > 0 then
    raise exception 'Postcondition failed: % backup_export_snapshot_rows row(s) still contain is_committee_managed', v_remaining_cm_json_rows;
  end if;

  select count(*)
    into v_remaining_rcn_json_rows
    from public.backup_export_snapshot_rows
   where row_data ? 'ration_card_no';

  if v_remaining_rcn_json_rows > 0 then
    raise exception 'Postcondition failed: % backup_export_snapshot_rows row(s) still contain ration_card_no', v_remaining_rcn_json_rows;
  end if;

  select count(*) into v_job_count from public.backup_export_jobs;
  select count(*) into v_snapshot_row_count from public.backup_export_snapshot_rows;
  select count(*)
    into v_houses_snapshot_row_count
    from public.backup_export_snapshot_rows
   where table_name = 'houses';

  if v_job_count <> pg_catalog.current_setting('mahall_migration.pre_job_count')::bigint or
     v_snapshot_row_count <> pg_catalog.current_setting('mahall_migration.pre_snapshot_row_count')::bigint or
     v_houses_snapshot_row_count <> pg_catalog.current_setting('mahall_migration.pre_houses_snapshot_row_count')::bigint then
    raise exception 'Postcondition failed: backup snapshot job or row counts changed unexpectedly';
  end if;

  if not exists (
    select 1
      from pg_catalog.pg_constraint as c
      join pg_catalog.pg_attribute as src_col
        on src_col.attrelid = c.conrelid
       and src_col.attnum = c.conkey[1]
       and not src_col.attisdropped
      join pg_catalog.pg_attribute as ref_col
        on ref_col.attrelid = c.confrelid
       and ref_col.attnum = c.confkey[1]
       and not ref_col.attisdropped
     where c.conrelid = 'public.backup_export_snapshot_rows'::regclass
       and c.confrelid = 'public.backup_export_jobs'::regclass
       and c.contype = 'f'
       and c.convalidated = true
       and c.confdeltype = 'c'
       and pg_catalog.array_length(c.conkey, 1) = 1
       and pg_catalog.array_length(c.confkey, 1) = 1
       and src_col.attname = 'job_id'
       and ref_col.attname = 'id'
  ) then
    raise exception 'Postcondition failed: validated ON DELETE CASCADE foreign key backup_export_snapshot_rows(job_id) -> backup_export_jobs(id) missing';
  end if;
end $$;

commit;
