create table public.houses (
  id uuid default gen_random_uuid() not null,
  mahall_house_number text not null,
  phone_number text not null,
  pin text not null,
  is_approved boolean default false,
  created_at timestamp without time zone default now(),
  status text default 'pending'::text,
  constraint houses_pkey primary key (id),
  constraint houses_mahall_house_number_key unique (mahall_house_number),
  constraint houses_phone_number_key unique (phone_number)
);

create table public.committee_members (
  id uuid default gen_random_uuid() not null,
  name text not null,
  phone_number text not null,
  role text default 'committee'::text not null,
  created_at timestamp without time zone default now(),
  user_id uuid not null,
  is_active boolean default true not null,
  constraint committee_members_role_check
    check (role = any (array['committee'::text, 'admin'::text])),
  constraint committee_members_pkey primary key (id),
  constraint committee_members_phone_number_key unique (phone_number),
  constraint committee_members_user_id_key unique (user_id),
  constraint committee_members_user_id_fkey
    foreign key (user_id) references auth.users (id) on delete restrict
);

create table public.house_details (
  id uuid default gen_random_uuid() not null,
  head_name text not null,
  house_name text not null,
  created_at timestamp with time zone default now(),
  house_type text,
  ration_card_no text,
  phone_number text not null,
  mahall_house_number text,
  house_id uuid,
  ration_card_type text,
  father_name text,
  father_alive boolean,
  mahall_ward_number text,
  whatsapp_number text,
  locality text,
  constraint house_type_check
    check (house_type = any (array['Oodu'::text, 'Terrace'::text, 'Rented'::text])),
  constraint ration_card_type_check
    check (
      ration_card_type = any (
        array[
          'Yellow (BPL)'::text,
          'Pink (AAY)'::text,
          'Blue (APL)'::text,
          'White (NPHH)'::text
        ]
      )
    ),
  constraint house_details_pkey primary key (id),
  constraint unique_mahall_house_number unique (mahall_house_number),
  constraint unique_phone_number unique (phone_number)
);

create table public.members (
  id uuid default gen_random_uuid() not null,
  house_id uuid,
  full_name text not null,
  gender text,
  age integer,
  occupation text,
  education text,
  disease text,
  is_handicapped boolean default false,
  created_at timestamp without time zone default now(),
  handicapped boolean default false,
  relation text,
  marital_status text,
  madrasa_education text,
  remarks text,
  constraint members_pkey primary key (id),
  constraint members_house_id_fkey
    foreign key (house_id) references public.houses (id) on delete cascade
);

create table public.approvals (
  id uuid default gen_random_uuid() not null,
  house_id uuid,
  approved_by uuid,
  status text,
  remark text,
  created_at timestamp without time zone default now(),
  constraint approvals_status_check
    check (status = any (array['approved'::text, 'rejected'::text])),
  constraint approvals_pkey primary key (id),
  constraint approvals_approved_by_fkey
    foreign key (approved_by) references public.committee_members (id),
  constraint approvals_house_id_fkey
    foreign key (house_id) references public.houses (id) on delete cascade
);

create function public.login_user(p_phone text, p_pin text)
returns table(id uuid, mahall_house_number text)
language plpgsql
as $$
begin
  return query
  select h.id, h.mahall_house_number
  from houses h
  where h.phone_number = p_phone
    and h.pin = p_pin
  limit 1;
end;
$$;

alter table public.approvals enable row level security;
alter table public.committee_members enable row level security;
alter table public.house_details enable row level security;
alter table public.houses enable row level security;
alter table public.members enable row level security;

create policy "allow all approvals" on public.approvals
  as permissive for all to public
  using (true) with check (true);

create policy "Allow all" on public.house_details
  as permissive for all to public
  using (true) with check (true);

create policy "Allow all" on public.houses
  as permissive for all to public
  using (true) with check (true);

create policy "Allow all" on public.members
  as permissive for all to public
  using (true) with check (true);

create policy "Allow insert houses" on public.houses
  as permissive for insert to anon
  with check (((length(phone_number) = 10) and (length(pin) = 4)));

create policy "Allow public read houses" on public.houses
  as permissive for select to anon
  using (true);

create policy "Allow read houses" on public.houses
  as permissive for select to anon
  using (true);

create policy "Allow update own house" on public.houses
  as permissive for update to anon
  using ((phone_number is not null))
  with check ((phone_number is not null));

create policy "allow insert houses" on public.houses
  as permissive for insert to public
  with check (true);

create policy "allow insert members" on public.members
  as permissive for insert to public
  with check (true);

create policy "allow select houses" on public.houses
  as permissive for select to public
  using (true);

create policy "allow select members" on public.members
  as permissive for select to public
  using (true);

GRANT USAGE ON SCHEMA public TO postgres, anon, authenticated, service_role;

grant references, trigger, truncate, maintain
  on table public.approvals to anon;
grant references, trigger, truncate, maintain
  on table public.approvals to authenticated;
grant references, trigger, truncate, maintain
  on table public.approvals to service_role;

grant select, insert, references, trigger, truncate, maintain, update
  on table public.committee_members to service_role;

grant all on table public.house_details to anon;
grant all on table public.house_details to authenticated;
grant select, insert, references, trigger, truncate, maintain, update
  on table public.house_details to service_role;

grant all on table public.houses to anon;
grant all on table public.houses to authenticated;
grant select, insert, references, trigger, truncate, maintain, update
  on table public.houses to service_role;

grant all on table public.members to anon;
grant all on table public.members to authenticated;
grant all on table public.members to service_role;

grant all on function public.login_user(p_phone text, p_pin text) to anon;
