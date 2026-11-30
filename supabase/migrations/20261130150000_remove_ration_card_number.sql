-- ============================================================================
-- Migration: 20261130150000_remove_ration_card_number.sql
-- Description: Permanently removes Ration Card Number (public.house_details.ration_card_no)
--              from the database schema, backup snapshot RPC, and existing
--              house_details backup snapshot JSON payloads.
--
-- Safety & Preservation:
-- - Atomic transaction with local lock_timeout and explicit table locks.
-- - Strict preflight assertions verify expected schema, RPC body, snapshot keys,
--   and absence of unexpected dependencies before any DDL/DML occurs.
-- - Preserves public.house_details.ration_card_type, ration_card_type_check
--   ('Yellow (BPL)', 'Pink (AAY)', 'Blue (APL)', 'White (NPHH)'), existing values,
--   other columns, household RLS policies, triggers, and client permissions.
-- - Preserves SECURITY DEFINER, empty search_path, authorization, TTL, MVCC
--   consistency, return structure, ownership, and service_role-only execution on
--   public.create_backup_export_snapshot(uuid, integer).
-- - Preserves existing backup_export_jobs rows, expected_counts, and FK links.
-- - Drops ration_card_no with RESTRICT (never CASCADE, never DROP IF EXISTS).
-- ============================================================================

begin;

set local lock_timeout = '5s';

-- Acquire locks in consistent parent-to-child order before validation and mutation
lock table public.backup_export_jobs in access exclusive mode;
lock table public.backup_export_snapshot_rows in access exclusive mode;
lock table public.house_details in access exclusive mode;

-- ============================================================================
-- 1. Strict Schema, Dependency, Snapshot & RPC Preflight Assertions
-- ============================================================================
do $$
declare
  v_ration_no_col record;
  v_ration_type_col record;
  v_ration_type_def text;
  v_ration_type_validated boolean;
  v_ration_type_option_count bigint;
  v_ration_type_matched_count bigint;
  v_fn_meta record;
  v_jobs_owner oid;
  v_rows_owner oid;
  v_dep_count bigint;
  v_other_proc_refs bigint;
  v_policy_refs bigint;
  v_view_refs bigint;
  v_trigger_refs bigint;
  v_unexpected_key_rows bigint;
  v_non_house_details_key_rows bigint;
  v_job_count bigint;
  v_snapshot_row_count bigint;
  v_house_details_snapshot_row_count bigint;
  v_card_type_json_rows bigint;
  v_card_type_table_summary text;
  v_col text;
  v_allowed_option text;
begin
  -- Preflight 1: Target table public.house_details exists with RLS enabled
  if not exists (
    select 1
      from pg_catalog.pg_class
     where oid = 'public.house_details'::regclass
       and relrowsecurity = true
  ) then
    raise exception 'Preflight failed: public.house_details missing or RLS disabled';
  end if;

  -- Preflight 2: ration_card_no exists as a live, nullable, scalar text column with no default
  select
    a.attnum,
    a.atttypid,
    a.atttypmod,
    a.attndims,
    a.attnotnull,
    a.atthasdef,
    a.attidentity::text as attidentity,
    a.attgenerated::text as attgenerated
  into v_ration_no_col
  from pg_catalog.pg_attribute as a
 where a.attrelid = 'public.house_details'::regclass
   and a.attname = 'ration_card_no'
   and a.attnum > 0
   and not a.attisdropped;

  if not found then
    raise exception 'Preflight failed: expected live column public.house_details.ration_card_no was not found';
  end if;

  if v_ration_no_col.atttypid <> 'text'::regtype or
     v_ration_no_col.atttypmod <> -1 or
     v_ration_no_col.attndims <> 0 or
     v_ration_no_col.attnotnull is distinct from false or
     v_ration_no_col.atthasdef is distinct from false or
     coalesce(v_ration_no_col.attidentity, '') <> '' or
     coalesce(v_ration_no_col.attgenerated, '') <> '' or
     exists (
       select 1
         from pg_catalog.pg_attrdef as ad
        where ad.adrelid = 'public.house_details'::regclass
          and ad.adnum = v_ration_no_col.attnum
     ) then
    raise exception 'Preflight failed: public.house_details.ration_card_no does not match expected nullable text no-default definition';
  end if;

  -- Preflight 3: ration_card_type column metadata and validated 4-option ration_card_type_check constraint are intact
  select
    a.attnum,
    a.atttypid,
    a.atttypmod,
    a.attndims,
    a.attnotnull,
    a.atthasdef,
    a.attidentity::text as attidentity,
    a.attgenerated::text as attgenerated
  into v_ration_type_col
  from pg_catalog.pg_attribute as a
 where a.attrelid = 'public.house_details'::regclass
   and a.attname = 'ration_card_type'
   and a.attnum > 0
   and not a.attisdropped;

  if not found then
    raise exception 'Preflight failed: public.house_details.ration_card_type is missing';
  end if;

  if v_ration_type_col.atttypid <> 'text'::regtype or
     v_ration_type_col.atttypmod <> -1 or
     v_ration_type_col.attndims <> 0 or
     v_ration_type_col.attnotnull is distinct from false or
     v_ration_type_col.atthasdef is distinct from false or
     coalesce(v_ration_type_col.attidentity, '') <> '' or
     coalesce(v_ration_type_col.attgenerated, '') <> '' or
     exists (
       select 1
         from pg_catalog.pg_attrdef as ad
        where ad.adrelid = 'public.house_details'::regclass
          and ad.adnum = v_ration_type_col.attnum
     ) then
    raise exception 'Preflight failed: public.house_details.ration_card_type does not match expected nullable scalar text no-default definition';
  end if;

  select pg_catalog.pg_get_constraintdef(c.oid), c.convalidated
    into v_ration_type_def, v_ration_type_validated
    from pg_catalog.pg_constraint as c
   where c.conrelid = 'public.house_details'::regclass
     and c.conname = 'ration_card_type_check'
     and c.contype = 'c';

  if v_ration_type_def is null then
    raise exception 'Preflight failed: ration_card_type_check constraint is missing on public.house_details';
  end if;

  if v_ration_type_validated is distinct from true then
    raise exception 'Preflight failed: ration_card_type_check constraint on public.house_details is not validated';
  end if;

  if v_ration_type_def !~ '\yration_card_type\y' or
     v_ration_type_def ~* '\yration_card_no\y' then
    raise exception 'Preflight failed: ration_card_type_check targets unexpected column (%)', v_ration_type_def;
  end if;

  foreach v_allowed_option in array array[
    'Yellow (BPL)',
    'Pink (AAY)',
    'Blue (APL)',
    'White (NPHH)'
  ] loop
    if position('''' || v_allowed_option || '''' in v_ration_type_def) = 0 then
      raise exception 'Preflight failed: ration_card_type_check missing expected option %', v_allowed_option;
    end if;
  end loop;

  select
    count(*),
    count(distinct m.captures[1]) filter (
      where m.captures[1] in (
        'Yellow (BPL)',
        'Pink (AAY)',
        'Blue (APL)',
        'White (NPHH)'
      )
    )
    into v_ration_type_option_count, v_ration_type_matched_count
    from pg_catalog.regexp_matches(v_ration_type_def, '''([^'']*)''', 'g') as m(captures);

  if v_ration_type_option_count <> 4 or v_ration_type_matched_count <> 4 then
    raise exception 'Preflight failed: ration_card_type_check does not match exact expected 4 allowed options (%)', v_ration_type_def;
  end if;

  -- Preflight 4: Existing authenticated household column privileges on preserved fields remain intact
  foreach v_col in array array[
    'house_id', 'mahall_house_number', 'head_name', 'father_name', 'father_alive',
    'house_name', 'mahall_ward_number', 'locality', 'phone_number', 'whatsapp_number',
    'house_type', 'ration_card_type'
  ] loop
    if not has_column_privilege('authenticated', 'public.house_details', v_col, 'INSERT') or
       not has_column_privilege('authenticated', 'public.house_details', v_col, 'UPDATE') then
      raise exception 'Preflight failed: authenticated lacks INSERT/UPDATE on public.house_details(%)', v_col;
    end if;
  end loop;

  -- Preflight 5: Backup snapshot tables, RLS, and parent/child foreign key exist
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

  -- Preflight 6: Snapshot RPC exists with exact signature, attributes, security, ownership, and baseline logic
  select
    p.prosrc,
    p.prosecdef,
    p.proconfig,
    p.proowner,
    r.rolname as owner_name,
    l.lanname as lang_name,
    p.prokind::text as prokind,
    p.proretset,
    p.prorettype,
    p.provolatile::text as provolatile,
    p.pronargs,
    p.proargnames,
    p.proargmodes,
    p.pronargdefaults,
    pg_catalog.pg_get_expr(p.proargdefaults, '0'::oid) as arg_defaults_expr,
    pg_catalog.pg_get_function_identity_arguments(p.oid) as identity_args,
    pg_catalog.pg_get_function_arguments(p.oid) as full_args,
    p.prosqlbody
  into v_fn_meta
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
  join pg_catalog.pg_roles as r on r.oid = p.proowner
 where p.oid = 'public.create_backup_export_snapshot(uuid, integer)'::regprocedure;

  if not found or
     v_fn_meta.prosrc is null or
     v_fn_meta.prosqlbody is not null or
     v_fn_meta.lang_name <> 'plpgsql' or
     v_fn_meta.prokind <> 'f' or
     v_fn_meta.proretset is distinct from false or
     v_fn_meta.prorettype <> 'jsonb'::regtype or
     v_fn_meta.provolatile <> 'v' or
     v_fn_meta.pronargs <> 2 or
     v_fn_meta.proargmodes is not null or
     v_fn_meta.proargnames is distinct from array['p_requesting_user_id', 'p_ttl_minutes']::text[] or
     v_fn_meta.identity_args <> 'p_requesting_user_id uuid, p_ttl_minutes integer' or
     v_fn_meta.pronargdefaults <> 1 or
     pg_catalog.btrim(coalesce(v_fn_meta.arg_defaults_expr, '')) <> '30' or
     v_fn_meta.full_args !~ '^p_requesting_user_id uuid,\s*p_ttl_minutes integer DEFAULT 30$' then
    raise exception 'Preflight failed: create_backup_export_snapshot signature, language, volatility, return type, or defaults differ from expected baseline';
  end if;

  if v_fn_meta.prosecdef is distinct from true or
     v_fn_meta.proconfig is null or
     not (v_fn_meta.proconfig @> ARRAY['search_path=""']::text[]) then
    raise exception 'Preflight failed: create_backup_export_snapshot security configuration differs from expected baseline';
  end if;

  select c.relowner
    into v_jobs_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.backup_export_jobs'::regclass;

  select c.relowner
    into v_rows_owner
    from pg_catalog.pg_class as c
   where c.oid = 'public.backup_export_snapshot_rows'::regclass;

  if v_fn_meta.proowner is null or
     v_fn_meta.proowner <> v_jobs_owner or
     v_fn_meta.proowner <> v_rows_owner or
     v_fn_meta.owner_name in ('anon', 'authenticated', 'authenticator', 'service_role') or
     not pg_catalog.pg_has_role(v_fn_meta.proowner, 'MEMBER') or
     (
       v_fn_meta.owner_name not in ('postgres', 'supabase_admin') and
       v_fn_meta.owner_name <> current_user::text
     ) then
    raise exception 'Preflight failed: create_backup_export_snapshot owner (%) differs from expected snapshot object owner',
      coalesce(v_fn_meta.owner_name, '<null>');
  end if;

  if has_function_privilege('public', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('anon', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') then
    raise exception 'Preflight failed: create_backup_export_snapshot execute privileges differ from expected baseline';
  end if;

  if v_fn_meta.prosrc !~* 'if\s+p_requesting_user_id\s+is\s+null\s+then' or
     v_fn_meta.prosrc !~* 'from\s+public\.committee_members\s+as\s+cm\s+where\s+cm\.user_id\s*=\s*p_requesting_user_id' or
     v_fn_meta.prosrc !~* 'coalesce\(\s*v_caller\.is_active\s*,\s*false\s*\)\s+is\s+false' or
     v_fn_meta.prosrc !~* 'v_caller\.role\s+not\s+in\s*\(\s*''admin''\s*,\s*''committee''\s*\)' or
     v_fn_meta.prosrc !~* 'v_ttl_minutes\s*:=\s*greatest\(\s*5\s*,\s*least\(\s*coalesce\(\s*p_ttl_minutes\s*,\s*30\s*\)\s*,\s*60\s*\)\s*\)' or
     v_fn_meta.prosrc !~* 'v_now\s*:=\s*pg_catalog\.clock_timestamp\(\)' or
     v_fn_meta.prosrc !~* 'v_expires_at\s*:=\s*v_now\s*\+\s*pg_catalog\.make_interval\(\s*mins\s*=>\s*v_ttl_minutes\s*\)' or
     v_fn_meta.prosrc !~* 'delete\s+from\s+public\.backup_export_jobs' or
     v_fn_meta.prosrc !~* 'insert\s+into\s+public\.backup_export_jobs' or
     v_fn_meta.prosrc !~* 'src_houses\s+as\s+\(' or
     v_fn_meta.prosrc !~* 'src_house_details\s+as\s+\(' or
     v_fn_meta.prosrc !~* '''ration_card_no'',\s*hd\.ration_card_no,' or
     v_fn_meta.prosrc !~* '''ration_card_type'',\s*hd\.ration_card_type,' or
     v_fn_meta.prosrc !~* 'from\s+public\.house_details\s+as\s+hd' or
     v_fn_meta.prosrc !~* 'src_members\s+as\s+\(' or
     v_fn_meta.prosrc !~* 'src_household_users\s+as\s+\(' or
     v_fn_meta.prosrc !~* 'src_approvals\s+as\s+\(' or
     v_fn_meta.prosrc !~* 'all_snapshot_rows\s+as\s+\(' or
     v_fn_meta.prosrc !~* 'inserted_snapshot_rows\s+as\s+\(' or
     v_fn_meta.prosrc !~* 'insert\s+into\s+public\.backup_export_snapshot_rows' or
     v_fn_meta.prosrc !~* 'update\s+public\.backup_export_jobs\s+set\s+expected_counts\s*=\s*v_expected_counts' or
     v_fn_meta.prosrc ~* '\yh\.pin\y' or
     v_fn_meta.prosrc ~* '\yauth\.users\y' then
    raise exception 'Preflight failed: create_backup_export_snapshot source differs from 20261128171500 baseline';
  end if;

  -- Preflight 7: Snapshot rows have no unexpected keys and no ration_card_no outside house_details
  select count(*)
    into v_unexpected_key_rows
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
            'ration_card_no',
            'house_type',
            'ration_card_type',
            'created_at'
          ]
        )
     );

  if v_unexpected_key_rows > 0 then
    raise exception 'Preflight failed: % house_details snapshot row(s) contain unexpected JSON keys', v_unexpected_key_rows;
  end if;

  select count(*)
    into v_non_house_details_key_rows
    from public.backup_export_snapshot_rows as r
   where r.table_name is distinct from 'house_details'
     and r.row_data ? 'ration_card_no';

  if v_non_house_details_key_rows > 0 then
    raise exception 'Preflight failed: % snapshot row(s) outside house_details unexpectedly contain ration_card_no', v_non_house_details_key_rows;
  end if;

  -- Preflight 8: No unexpected database dependencies reference ration_card_no
  select count(*)
    into v_dep_count
    from pg_catalog.pg_depend as d
   where d.refclassid = 'pg_catalog.pg_class'::regclass
     and d.refobjid = 'public.house_details'::regclass
     and d.refobjsubid = v_ration_no_col.attnum;

  if v_dep_count > 0 then
    raise exception 'Preflight failed: % catalog dependency object(s) exist on public.house_details.ration_card_no', v_dep_count;
  end if;

  select count(*)
    into v_other_proc_refs
    from pg_catalog.pg_proc as p
    join pg_catalog.pg_namespace as n on n.oid = p.pronamespace
   where n.nspname not in ('pg_catalog', 'information_schema')
     and p.prokind in ('f', 'p', 'w')
     and p.oid <> 'public.create_backup_export_snapshot(uuid, integer)'::regprocedure
     and (
       coalesce(p.prosrc, '') ~* '\yration_card_no\y'
       or (
         p.prosqlbody is not null
         and pg_catalog.pg_get_functiondef(p.oid) ~* '\yration_card_no\y'
       )
     );

  if v_other_proc_refs > 0 then
    raise exception 'Preflight failed: % other database function(s) reference ration_card_no', v_other_proc_refs;
  end if;

  select count(*)
    into v_policy_refs
    from pg_catalog.pg_policies
   where coalesce(qual, '') ~* '\yration_card_no\y'
      or coalesce(with_check, '') ~* '\yration_card_no\y';

  if v_policy_refs > 0 then
    raise exception 'Preflight failed: % RLS policy(ies) reference ration_card_no', v_policy_refs;
  end if;

  select count(*)
    into v_view_refs
    from pg_catalog.pg_class as c
    join pg_catalog.pg_namespace as n on n.oid = c.relnamespace
   where n.nspname not in ('pg_catalog', 'information_schema')
     and c.relkind in ('v', 'm')
     and pg_catalog.pg_get_viewdef(c.oid, true) ~* '\yration_card_no\y';

  if v_view_refs > 0 then
    raise exception 'Preflight failed: % view(s) reference ration_card_no', v_view_refs;
  end if;

  select count(*)
    into v_trigger_refs
    from pg_catalog.pg_trigger as t
   where not t.tgisinternal
     and pg_catalog.pg_get_triggerdef(t.oid, true) ~* '\yration_card_no\y';

  if v_trigger_refs > 0 then
    raise exception 'Preflight failed: % trigger(s) reference ration_card_no', v_trigger_refs;
  end if;

  -- Record baseline counts, Ration Card Type distribution, and function owner for postcondition verification
  select count(*) into v_job_count from public.backup_export_jobs;
  select count(*) into v_snapshot_row_count from public.backup_export_snapshot_rows;
  select count(*)
    into v_house_details_snapshot_row_count
    from public.backup_export_snapshot_rows
   where table_name = 'house_details';
  select count(*)
    into v_card_type_json_rows
    from public.backup_export_snapshot_rows
   where table_name = 'house_details'
     and row_data ? 'ration_card_type';
  select pg_catalog.jsonb_build_object(
    'total', count(*),
    'null', count(*) filter (where ration_card_type is null),
    'yellow', count(*) filter (where ration_card_type = 'Yellow (BPL)'),
    'pink', count(*) filter (where ration_card_type = 'Pink (AAY)'),
    'blue', count(*) filter (where ration_card_type = 'Blue (APL)'),
    'white', count(*) filter (where ration_card_type = 'White (NPHH)')
  )::text
    into v_card_type_table_summary
    from public.house_details;

  perform pg_catalog.set_config('mahall_migration.pre_job_count', v_job_count::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_snapshot_row_count', v_snapshot_row_count::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_house_details_snapshot_row_count', v_house_details_snapshot_row_count::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_card_type_json_rows', v_card_type_json_rows::text, true);
  perform pg_catalog.set_config('mahall_migration.pre_card_type_table_summary', v_card_type_table_summary, true);
  perform pg_catalog.set_config('mahall_migration.pre_snapshot_fn_owner', v_fn_meta.proowner::text, true);
end $$;

-- ============================================================================
-- 2. Replace create_backup_export_snapshot(uuid, integer) without ration_card_no
--    Preserves SECURITY DEFINER, empty search_path, caller authorization,
--    TTL handling, MVCC snapshot consistency, return shape, and ownership.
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
          'is_committee_managed', h.is_committee_managed,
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
-- 3. Remove ration_card_no from Existing house_details Snapshot JSON Rows Only
--    Preserves all backup_export_jobs rows, expected_counts, other tables,
--    and all remaining keys (including ration_card_type) in house_details rows.
-- ============================================================================
update public.backup_export_snapshot_rows
   set row_data = row_data - 'ration_card_no'
 where table_name = 'house_details'
   and row_data ? 'ration_card_no';

-- ============================================================================
-- 4. Drop public.house_details.ration_card_no Using RESTRICT (Never CASCADE)
-- ============================================================================
alter table public.house_details
  drop column ration_card_no restrict;

-- ============================================================================
-- 5. Post-Migration Verification Assertions
-- ============================================================================
do $$
declare
  v_col text;
  v_policy text;
  v_allowed_option text;
  v_ration_type_col record;
  v_ration_type_def text;
  v_ration_type_validated boolean;
  v_ration_type_option_count bigint;
  v_ration_type_matched_count bigint;
  v_card_type_table_summary text;
  v_fn_meta record;
  v_invalid_card_types bigint;
  v_remaining_json_key_rows bigint;
  v_card_type_json_rows bigint;
  v_job_count bigint;
  v_snapshot_row_count bigint;
  v_house_details_snapshot_row_count bigint;
begin
  -- Postcheck 1: ration_card_no is completely gone from public.house_details
  if exists (
    select 1
      from pg_catalog.pg_attribute as a
     where a.attrelid = 'public.house_details'::regclass
       and a.attname = 'ration_card_no'
       and a.attnum > 0
       and not a.attisdropped
  ) or exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'house_details'
       and column_name = 'ration_card_no'
  ) then
    raise exception 'Postcondition failed: public.house_details.ration_card_no still exists';
  end if;

  -- Postcheck 2: ration_card_type column metadata, check constraint, and data values remain intact
  select
    a.attnum,
    a.atttypid,
    a.atttypmod,
    a.attndims,
    a.attnotnull,
    a.atthasdef,
    a.attidentity::text as attidentity,
    a.attgenerated::text as attgenerated
  into v_ration_type_col
  from pg_catalog.pg_attribute as a
 where a.attrelid = 'public.house_details'::regclass
   and a.attname = 'ration_card_type'
   and a.attnum > 0
   and not a.attisdropped;

  if not found then
    raise exception 'Postcondition failed: public.house_details.ration_card_type missing';
  end if;

  if v_ration_type_col.atttypid <> 'text'::regtype or
     v_ration_type_col.atttypmod <> -1 or
     v_ration_type_col.attndims <> 0 or
     v_ration_type_col.attnotnull is distinct from false or
     v_ration_type_col.atthasdef is distinct from false or
     coalesce(v_ration_type_col.attidentity, '') <> '' or
     coalesce(v_ration_type_col.attgenerated, '') <> '' or
     exists (
       select 1
         from pg_catalog.pg_attrdef as ad
        where ad.adrelid = 'public.house_details'::regclass
          and ad.adnum = v_ration_type_col.attnum
     ) then
    raise exception 'Postcondition failed: public.house_details.ration_card_type metadata drifted from nullable scalar text no-default definition';
  end if;

  select pg_catalog.pg_get_constraintdef(c.oid), c.convalidated
    into v_ration_type_def, v_ration_type_validated
    from pg_catalog.pg_constraint as c
   where c.conrelid = 'public.house_details'::regclass
     and c.conname = 'ration_card_type_check'
     and c.contype = 'c';

  if v_ration_type_def is null then
    raise exception 'Postcondition failed: ration_card_type_check constraint missing';
  end if;

  if v_ration_type_validated is distinct from true then
    raise exception 'Postcondition failed: ration_card_type_check constraint is not validated';
  end if;

  if v_ration_type_def !~ '\yration_card_type\y' or
     v_ration_type_def ~* '\yration_card_no\y' then
    raise exception 'Postcondition failed: ration_card_type_check targets unexpected column (%)', v_ration_type_def;
  end if;

  foreach v_allowed_option in array array[
    'Yellow (BPL)',
    'Pink (AAY)',
    'Blue (APL)',
    'White (NPHH)'
  ] loop
    if position('''' || v_allowed_option || '''' in v_ration_type_def) = 0 then
      raise exception 'Postcondition failed: ration_card_type_check lost option %', v_allowed_option;
    end if;
  end loop;

  select
    count(*),
    count(distinct m.captures[1]) filter (
      where m.captures[1] in (
        'Yellow (BPL)',
        'Pink (AAY)',
        'Blue (APL)',
        'White (NPHH)'
      )
    )
    into v_ration_type_option_count, v_ration_type_matched_count
    from pg_catalog.regexp_matches(v_ration_type_def, '''([^'']*)''', 'g') as m(captures);

  if v_ration_type_option_count <> 4 or v_ration_type_matched_count <> 4 then
    raise exception 'Postcondition failed: ration_card_type_check does not match exact expected 4 allowed options (%)', v_ration_type_def;
  end if;

  select count(*)
    into v_invalid_card_types
    from public.house_details
   where ration_card_type is not null
     and ration_card_type not in (
       'Yellow (BPL)',
       'Pink (AAY)',
       'Blue (APL)',
       'White (NPHH)'
     );

  if v_invalid_card_types > 0 then
    raise exception 'Postcondition failed: % house_details row(s) have unexpected ration_card_type value', v_invalid_card_types;
  end if;

  select pg_catalog.jsonb_build_object(
    'total', count(*),
    'null', count(*) filter (where ration_card_type is null),
    'yellow', count(*) filter (where ration_card_type = 'Yellow (BPL)'),
    'pink', count(*) filter (where ration_card_type = 'Pink (AAY)'),
    'blue', count(*) filter (where ration_card_type = 'Blue (APL)'),
    'white', count(*) filter (where ration_card_type = 'White (NPHH)')
  )::text
    into v_card_type_table_summary
    from public.house_details;

  if v_card_type_table_summary <> pg_catalog.current_setting('mahall_migration.pre_card_type_table_summary') then
    raise exception 'Postcondition failed: public.house_details ration_card_type data changed unexpectedly (% -> %)',
      pg_catalog.current_setting('mahall_migration.pre_card_type_table_summary'),
      v_card_type_table_summary;
  end if;

  -- Postcheck 3: Preserved columns, RLS, policies, constraints, triggers, and client grants intact
  foreach v_col in array array[
    'id', 'house_id', 'mahall_house_number', 'head_name', 'father_name',
    'father_alive', 'house_name', 'mahall_ward_number', 'locality',
    'phone_number', 'whatsapp_number', 'house_type', 'ration_card_type',
    'created_at', 'updated_at', 'row_version'
  ] loop
    if not exists (
      select 1
        from pg_catalog.pg_attribute as a
       where a.attrelid = 'public.house_details'::regclass
         and a.attname = v_col
         and a.attnum > 0
         and not a.attisdropped
    ) then
      raise exception 'Postcondition failed: preserved column public.house_details.% is missing', v_col;
    end if;
  end loop;

  foreach v_col in array array[
    'house_id', 'mahall_house_number', 'head_name', 'father_name', 'father_alive',
    'house_name', 'mahall_ward_number', 'locality', 'phone_number', 'whatsapp_number',
    'house_type', 'ration_card_type'
  ] loop
    if not has_column_privilege('authenticated', 'public.house_details', v_col, 'INSERT') or
       not has_column_privilege('authenticated', 'public.house_details', v_col, 'UPDATE') then
      raise exception 'Postcondition failed: authenticated lost INSERT/UPDATE privilege on public.house_details(%)', v_col;
    end if;
  end loop;

  if not has_table_privilege('authenticated', 'public.house_details', 'SELECT') or
     has_column_privilege('authenticated', 'public.house_details', 'updated_at', 'INSERT') or
     has_column_privilege('authenticated', 'public.house_details', 'updated_at', 'UPDATE') or
     has_column_privilege('authenticated', 'public.house_details', 'row_version', 'INSERT') or
     has_column_privilege('authenticated', 'public.house_details', 'row_version', 'UPDATE') then
    raise exception 'Postcondition failed: house_details role privileges drifted';
  end if;

  foreach v_policy in array array[
    'house_details_owner_select',
    'house_details_owner_insert',
    'house_details_owner_update'
  ] loop
    if not exists (
      select 1
        from pg_catalog.pg_policy
       where polrelid = 'public.house_details'::regclass
         and polname = v_policy
    ) then
      raise exception 'Postcondition failed: RLS policy % missing on public.house_details', v_policy;
    end if;
  end loop;

  if not exists (
    select 1
      from pg_catalog.pg_trigger
     where tgrelid = 'public.house_details'::regclass
       and tgname = 'trg_enforce_house_details_integrity'
       and not tgisinternal
  ) or not exists (
    select 1
      from pg_catalog.pg_trigger
     where tgrelid = 'public.house_details'::regclass
       and tgname = 'trg_z_house_details_autosave_metadata'
       and not tgisinternal
  ) then
    raise exception 'Postcondition failed: expected trigger missing on public.house_details';
  end if;

  -- Postcheck 4: Snapshot RPC signature, attributes, security, ownership, service_role-only execution, and cleaned definition
  select
    p.prosrc,
    p.prosecdef,
    p.proconfig,
    p.proowner,
    l.lanname as lang_name,
    p.prokind::text as prokind,
    p.proretset,
    p.prorettype,
    p.provolatile::text as provolatile,
    p.pronargs,
    p.proargnames,
    p.proargmodes,
    p.pronargdefaults,
    pg_catalog.pg_get_expr(p.proargdefaults, '0'::oid) as arg_defaults_expr,
    pg_catalog.pg_get_function_identity_arguments(p.oid) as identity_args,
    pg_catalog.pg_get_function_arguments(p.oid) as full_args,
    p.prosqlbody
  into v_fn_meta
  from pg_catalog.pg_proc as p
  join pg_catalog.pg_language as l on l.oid = p.prolang
 where p.oid = 'public.create_backup_export_snapshot(uuid, integer)'::regprocedure;

  if not found or
     v_fn_meta.prosrc is null or
     v_fn_meta.prosqlbody is not null or
     v_fn_meta.lang_name <> 'plpgsql' or
     v_fn_meta.prokind <> 'f' or
     v_fn_meta.proretset is distinct from false or
     v_fn_meta.prorettype <> 'jsonb'::regtype or
     v_fn_meta.provolatile <> 'v' or
     v_fn_meta.pronargs <> 2 or
     v_fn_meta.proargmodes is not null or
     v_fn_meta.proargnames is distinct from array['p_requesting_user_id', 'p_ttl_minutes']::text[] or
     v_fn_meta.identity_args <> 'p_requesting_user_id uuid, p_ttl_minutes integer' or
     v_fn_meta.pronargdefaults <> 1 or
     pg_catalog.btrim(coalesce(v_fn_meta.arg_defaults_expr, '')) <> '30' or
     v_fn_meta.full_args !~ '^p_requesting_user_id uuid,\s*p_ttl_minutes integer DEFAULT 30$' then
    raise exception 'Postcondition failed: create_backup_export_snapshot signature, language, volatility, return type, or defaults drifted';
  end if;

  if v_fn_meta.prosecdef is distinct from true or
     v_fn_meta.proconfig is null or
     not (v_fn_meta.proconfig @> ARRAY['search_path=""']::text[]) or
     v_fn_meta.proowner::text <> pg_catalog.current_setting('mahall_migration.pre_snapshot_fn_owner') or
     has_function_privilege('public', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('anon', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.create_backup_export_snapshot(uuid, integer)', 'EXECUTE') then
    raise exception 'Postcondition failed: create_backup_export_snapshot security/ownership properties drifted';
  end if;

  if v_fn_meta.prosrc ~* '\yration_card_no\y' or
     v_fn_meta.prosrc !~* 'if\s+p_requesting_user_id\s+is\s+null\s+then' or
     v_fn_meta.prosrc !~* 'from\s+public\.committee_members\s+as\s+cm\s+where\s+cm\.user_id\s*=\s*p_requesting_user_id' or
     v_fn_meta.prosrc !~* 'coalesce\(\s*v_caller\.is_active\s*,\s*false\s*\)\s+is\s+false' or
     v_fn_meta.prosrc !~* 'v_caller\.role\s+not\s+in\s*\(\s*''admin''\s*,\s*''committee''\s*\)' or
     v_fn_meta.prosrc !~* 'v_ttl_minutes\s*:=\s*greatest\(\s*5\s*,\s*least\(\s*coalesce\(\s*p_ttl_minutes\s*,\s*30\s*\)\s*,\s*60\s*\)\s*\)' or
     v_fn_meta.prosrc !~ '''ration_card_type'',\s*hd\.ration_card_type,' or
     v_fn_meta.prosrc ~* '\yh\.pin\y' or
     v_fn_meta.prosrc ~* '\yauth\.users\y' then
    raise exception 'Postcondition failed: create_backup_export_snapshot source validation failed';
  end if;

  -- Postcheck 5: Globally clean snapshot rows without dropping jobs, rows, or ration_card_type
  select count(*)
    into v_remaining_json_key_rows
    from public.backup_export_snapshot_rows
   where row_data ? 'ration_card_no';

  if v_remaining_json_key_rows > 0 then
    raise exception 'Postcondition failed: % backup_export_snapshot_rows row(s) still contain ration_card_no', v_remaining_json_key_rows;
  end if;

  select count(*)
    into v_card_type_json_rows
    from public.backup_export_snapshot_rows
   where table_name = 'house_details'
     and row_data ? 'ration_card_type';

  if v_card_type_json_rows <> pg_catalog.current_setting('mahall_migration.pre_card_type_json_rows')::bigint then
    raise exception 'Postcondition failed: house_details snapshot ration_card_type count changed from % to %',
      pg_catalog.current_setting('mahall_migration.pre_card_type_json_rows'),
      v_card_type_json_rows;
  end if;

  select count(*) into v_job_count from public.backup_export_jobs;
  select count(*) into v_snapshot_row_count from public.backup_export_snapshot_rows;
  select count(*)
    into v_house_details_snapshot_row_count
    from public.backup_export_snapshot_rows
   where table_name = 'house_details';

  if v_job_count <> pg_catalog.current_setting('mahall_migration.pre_job_count')::bigint or
     v_snapshot_row_count <> pg_catalog.current_setting('mahall_migration.pre_snapshot_row_count')::bigint or
     v_house_details_snapshot_row_count <> pg_catalog.current_setting('mahall_migration.pre_house_details_snapshot_row_count')::bigint then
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
