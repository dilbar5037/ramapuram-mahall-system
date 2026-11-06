grant select, insert, update on table public.houses to service_role;
grant select, insert, update on table public.house_details to service_role;
grant select, insert, update on table public.members to service_role;
GRANT DELETE ON public.members TO service_role;

do $$
declare
  orphan_count bigint;
  constraint_exists boolean;
  sequence_name text;
begin
  for sequence_name in
    select pg_catalog.format('%I.%I', sequence_schema.nspname, sequence_row.relname)
      from pg_catalog.pg_class as sequence_row
      join pg_catalog.pg_namespace as sequence_schema
        on sequence_schema.oid = sequence_row.relnamespace
      join pg_catalog.pg_depend as dependency
        on dependency.objid = sequence_row.oid
       and dependency.classid = 'pg_catalog.pg_class'::regclass
       and dependency.refclassid = 'pg_catalog.pg_class'::regclass
      where sequence_row.relkind = 'S'
        and dependency.deptype in ('a', 'i')
        and dependency.refobjid in (
          'public.houses'::regclass,
          'public.house_details'::regclass,
          'public.members'::regclass
        )
  loop
    execute pg_catalog.format(
      'grant usage on sequence %s to service_role',
      sequence_name
    );
  end loop;

  lock table public.houses, public.house_details
    in share row exclusive mode;

  select count(*)
    into orphan_count
    from public.house_details as details
    where details.house_id is not null
      and not exists (
        select 1
          from public.houses as house
          where house.id::text = details.house_id::text
      );

  if orphan_count > 0 then
    raise exception 'Cannot add household foreign key: % orphaned household-details rows exist',
      orphan_count;
  end if;

  select exists (
    select 1
      from pg_catalog.pg_constraint as constraint_row
      where constraint_row.conrelid = 'public.house_details'::regclass
        and constraint_row.conname = 'house_details_house_id_fkey'
  ) into constraint_exists;

  if not constraint_exists then
    alter table public.house_details
      add constraint house_details_house_id_fkey
      foreign key (house_id)
      references public.houses (id)
      on delete cascade;
  end if;
end;
$$;
