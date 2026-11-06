create or replace function public.set_committee_member_role_safely(
  target_member_id text,
  new_role text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  current_role text;
  target_is_active boolean;
  has_replacement_admin boolean;
  updated_member jsonb;
begin
  if new_role not in ('admin', 'committee') then
    raise exception using errcode = '22023', message = 'Invalid role';
  end if;

  perform pg_advisory_xact_lock(771902, 1);

  select cm.role::text, cm.is_active
    into current_role, target_is_active
    from public.committee_members as cm
    where cm.id::text = target_member_id
    for update;

  if not found then
    raise exception using errcode = 'P0002', message = 'Target member not found';
  end if;

  if current_role = 'admin'
    and new_role = 'committee'
    and target_is_active
  then
    select exists (
      select 1
        from public.committee_members as cm
        where cm.role::text = 'admin'
          and cm.is_active
          and cm.id::text <> target_member_id
    ) into has_replacement_admin;

    if not has_replacement_admin then
      raise exception using
        errcode = '23514',
        message = 'At least one active admin must remain';
    end if;
  end if;

  update public.committee_members as cm
    set role = (jsonb_populate_record(
      cm,
      jsonb_build_object('role', new_role)
    )).role
    where cm.id::text = target_member_id
    returning jsonb_build_object(
      'id', cm.id,
      'name', cm.name,
      'phone_number', cm.phone_number,
      'role', cm.role,
      'is_active', cm.is_active
    ) into updated_member;

  return updated_member;
end;
$$;

create or replace function public.deactivate_committee_member_safely(
  target_member_id text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  target_role text;
  target_is_active boolean;
  has_replacement_admin boolean;
begin
  perform pg_advisory_xact_lock(771902, 1);

  select cm.role::text, cm.is_active
    into target_role, target_is_active
    from public.committee_members as cm
    where cm.id::text = target_member_id
    for update;

  if not found then
    raise exception using errcode = 'P0002', message = 'Target member not found';
  end if;
  if not target_is_active then
    raise exception using errcode = 'P0001', message = 'Account is already inactive';
  end if;

  if target_role = 'admin' then
    select exists (
      select 1
        from public.committee_members as cm
        where cm.role::text = 'admin'
          and cm.is_active
          and cm.id::text <> target_member_id
    ) into has_replacement_admin;

    if not has_replacement_admin then
      raise exception using
        errcode = '23514',
        message = 'At least one active admin must remain';
    end if;
  end if;

  update public.committee_members
    set is_active = false
    where id::text = target_member_id;

  return true;
end;
$$;

revoke all on function public.set_committee_member_role_safely(text, text)
  from public, anon, authenticated;
revoke all on function public.deactivate_committee_member_safely(text)
  from public, anon, authenticated;
grant execute on function public.set_committee_member_role_safely(text, text)
  to service_role;
grant execute on function public.deactivate_committee_member_safely(text)
  to service_role;
