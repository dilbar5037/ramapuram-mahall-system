-- ============================================================================
-- Migration: 20261220020000_log_household_approvals.sql
-- Description: Updates public.staff_approve_household(uuid, uuid) to insert
--              an approval audit row into public.approvals atomically upon
--              approval, and idempotently backfills any already-approved
--              households missing an 'approved' row in public.approvals.
-- ============================================================================

begin;

create or replace function public.staff_approve_household(
  p_staff_user_id uuid,
  p_house_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff record;
  v_locks jsonb;
  v_house_status text;
  v_is_approved boolean;
  v_comp jsonb;
  v_approved_row record;
  v_err_msg text;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  if p_house_id is null then
    raise exception 'Valid household ID is required' using errcode = '22023';
  end if;

  select cm.id, cm.name, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
     for share;

  if not found or coalesce(v_staff.is_active, false) is false or
     v_staff.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  v_locks := public.acquire_household_mutation_locks(p_house_id);
  v_house_status := coalesce(v_locks ->> 'status', '');
  v_is_approved := coalesce((v_locks ->> 'is_approved')::boolean, false);

  if v_house_status = 'approved' or v_is_approved then
    raise exception 'Household is already approved'
      using errcode = 'P0004', hint = 'ALREADY_APPROVED';
  end if;

  if v_house_status <> 'pending' then
    raise exception 'Household must be pending review before it can be approved'
      using errcode = 'P0004', hint = 'INVALID_STATUS';
  end if;

  v_comp := public.compute_household_completeness(p_house_id);

  if not coalesce((v_comp ->> 'is_complete')::boolean, false) then
    if not coalesce((v_comp ->> 'has_details')::boolean, false) or
       not coalesce((v_comp ->> 'has_head_name')::boolean, false) or
       not coalesce((v_comp ->> 'has_house_name')::boolean, false) or
       not coalesce((v_comp ->> 'has_valid_phone')::boolean, false) then
      v_err_msg := 'Household cannot be approved: complete head name, house name, and valid contact phone first.';
    elsif not coalesce((v_comp ->> 'has_expected_member_count')::boolean, false) then
      v_err_msg := 'Household cannot be approved: expected number of members is missing. Reconcile the expected member count first.';
    elsif coalesce((v_comp ->> 'legacy_hea_member_count')::integer, 0) > 0 then
      v_err_msg := 'Household cannot be approved: resolve incomplete legacy "hea" member relationship(s) first.';
    elsif not coalesce((v_comp ->> 'has_head_member')::boolean, false) then
      v_err_msg := 'Household cannot be approved: Household Head member record (Relation = Head) is missing.';
    elsif not coalesce((v_comp ->> 'head_member_valid')::boolean, false) then
      v_err_msg := 'Household cannot be approved: Household Head member must have valid full name and gender.';
    elsif not coalesce((v_comp ->> 'head_name_matches')::boolean, false) then
      v_err_msg := 'Household cannot be approved: Household Head Name in House Details must match the Household Head member full name.';
    elsif not coalesce((v_comp ->> 'has_at_least_one_member')::boolean, false) then
      v_err_msg := 'Household cannot be approved: at least one family member is required.';
    elsif not coalesce((v_comp ->> 'all_members_entered')::boolean, false) then
      v_err_msg := format(
        'Household cannot be approved: registered member count (%s) does not match expected member count (%s).',
        v_comp ->> 'actual_member_count',
        v_comp ->> 'expected_member_count'
      );
    else
      v_err_msg := format(
        'Household cannot be approved: %s family member(s) are missing full name or valid gender (Male, Female, or Other).',
        v_comp ->> 'incomplete_member_count'
      );
    end if;

    raise exception '%', v_err_msg
      using errcode = '22023',
            hint = 'INCOMPLETE_HOUSEHOLD',
            detail = v_comp::text;
  end if;

  update public.houses
     set is_approved = true,
         status = 'approved'
   where id = p_house_id
     and status = 'pending'
     and coalesce(is_approved, false) = false
  returning id, mahall_house_number, status, is_approved
       into v_approved_row;

  if not found then
    raise exception 'Household state changed concurrently before approval could complete.'
      using errcode = '40001';
  end if;

  insert into public.approvals (
    house_id,
    approved_by,
    approver_name,
    approver_role,
    status,
    remark
  )
  values (
    p_house_id,
    v_staff.id,
    coalesce(nullif(pg_catalog.btrim(v_staff.name), ''), v_staff.role),
    v_staff.role,
    'approved',
    null
  );

  v_comp := v_comp || pg_catalog.jsonb_build_object(
    'household_status', 'approved',
    'is_approved', true
  );

  return pg_catalog.jsonb_build_object(
    'household', pg_catalog.jsonb_build_object(
      'id', v_approved_row.id,
      'mahall_house_number', v_approved_row.mahall_house_number,
      'status', v_approved_row.status,
      'is_approved', coalesce(v_approved_row.is_approved, true)
    ),
    'completeness', v_comp
  );
end;
$$;

revoke all on function public.staff_approve_household(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.staff_approve_household(uuid, uuid)
  to service_role;

-- Idempotent backfill for already-approved households missing an 'approved'
-- row in public.approvals. Uses matching approve_household activity log when
-- available (with FK-safe left join to committee_members).
do $backfill$
begin
  if pg_catalog.to_regclass('public.committee_activity_logs') is not null then
    insert into public.approvals (
      house_id,
      approved_by,
      approver_name,
      approver_role,
      status,
      remark,
      created_at
    )
    select
      h.id,
      cm.id,
      coalesce(nullif(pg_catalog.btrim(al.actor_name), ''), 'Historical Approval'),
      coalesce(nullif(pg_catalog.btrim(al.actor_role), ''), 'admin'),
      'approved',
      case
        when al.target_id is not null then null
        else 'Backfilled from existing approved household'
      end,
      coalesce(al.created_at::timestamp, h.created_at, pg_catalog.now()::timestamp)
    from public.houses as h
    left join lateral (
      select
        cal.actor_committee_member_id,
        cal.actor_name,
        cal.actor_role,
        cal.target_id,
        cal.created_at
      from public.committee_activity_logs as cal
      where cal.action = 'approve_household'
        and cal.target_type = 'house'
        and cal.target_id = h.id::text
      order by cal.created_at desc
      limit 1
    ) as al on true
    left join public.committee_members as cm
      on cm.id = al.actor_committee_member_id
    where (h.status = 'approved' or coalesce(h.is_approved, false) = true)
      and not exists (
        select 1
          from public.approvals as a
         where a.house_id = h.id
           and a.status = 'approved'
      );
  else
    insert into public.approvals (
      house_id,
      approved_by,
      approver_name,
      approver_role,
      status,
      remark,
      created_at
    )
    select
      h.id,
      null,
      'Historical Approval',
      'admin',
      'approved',
      'Backfilled from existing approved household',
      coalesce(h.created_at, pg_catalog.now()::timestamp)
    from public.houses as h
    where (h.status = 'approved' or coalesce(h.is_approved, false) = true)
      and not exists (
        select 1
          from public.approvals as a
         where a.house_id = h.id
           and a.status = 'approved'
      );
  end if;
end;
$backfill$;

-- Post-migration verification assertions
do $verify$
declare
  v_proc record;
  v_missing_count bigint;
begin
  select p.prosecdef, p.prosrc
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.staff_approve_household(uuid, uuid)');

  if not found or v_proc.prosecdef is distinct from true then
    raise exception 'Migration assertion failed: staff_approve_household must be SECURITY DEFINER';
  end if;

  if has_function_privilege('public', 'public.staff_approve_household(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('anon', 'public.staff_approve_household(uuid, uuid)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.staff_approve_household(uuid, uuid)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.staff_approve_household(uuid, uuid)', 'EXECUTE') then
    raise exception 'Migration assertion failed: staff_approve_household execute privileges must be service_role only';
  end if;

  if v_proc.prosrc !~* 'insert\s+into\s+public\.approvals' then
    raise exception 'Migration assertion failed: staff_approve_household does not insert into public.approvals';
  end if;

  select count(*)
    into v_missing_count
    from public.houses as h
   where (h.status = 'approved' or coalesce(h.is_approved, false) = true)
     and not exists (
       select 1
         from public.approvals as a
        where a.house_id = h.id
          and a.status = 'approved'
     );

  if v_missing_count > 0 then
    raise exception 'Migration assertion failed: % approved house(s) still lack an approved row in public.approvals', v_missing_count;
  end if;
end;
$verify$;

commit;
