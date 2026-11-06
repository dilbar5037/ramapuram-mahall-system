create table public.committee_member_phone_sync_operations (
  operation_id uuid primary key default gen_random_uuid(),
  member_id text not null unique,
  user_id uuid not null,
  expected_phone text not null,
  desired_phone text not null,
  expected_name text not null,
  desired_name text,
  name_requested boolean not null default false,
  created_at timestamptz not null default now(),
  constraint committee_member_phone_sync_name_check
    check (
      (name_requested and desired_name is not null)
      or (not name_requested and desired_name is null)
    )
);

alter table public.committee_member_phone_sync_operations enable row level security;

revoke all on table public.committee_member_phone_sync_operations
  from public, anon, authenticated;
grant select, insert, update, delete
  on table public.committee_member_phone_sync_operations
  to service_role;
