create or replace function public.remove_household_safely(
  target_house_id text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  household_id_text text;
  deleted_house_count integer;
begin
  if target_house_id is null
    or length(target_house_id) = 0
    or length(target_house_id) > 128
    or target_house_id !~ '^[A-Za-z0-9][A-Za-z0-9_-]*$'
  then
    raise exception using errcode = '22023', message = 'Invalid household ID';
  end if;

  select h.id::text
    into household_id_text
    from public.houses as h
    where h.id::text = target_house_id
    for update;

  if not found then
    raise exception using errcode = 'P0002', message = 'Household not found';
  end if;

  delete from public.house_details as hd
    where hd.house_id::text = household_id_text;

  delete from public.houses as h
    where h.id::text = household_id_text;

  get diagnostics deleted_house_count = row_count;
  if deleted_house_count <> 1 then
    raise exception using errcode = 'P0002', message = 'Household not found';
  end if;

  return true;
end;
$$;

revoke all on function public.remove_household_safely(text)
  from public, anon, authenticated;
grant execute on function public.remove_household_safely(text)
  to service_role;
