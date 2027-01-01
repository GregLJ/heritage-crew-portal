-- 0001_auth_link.sql (S02)
-- Links a member to a Supabase login and adds the admin flag.
-- Run once, after 0000_baseline.sql, on a new charter's database.
--
-- Reconstructed 2027-01-01 from the live Heritage database, where it is already
-- applied. Running it there again fails on the first statement and changes nothing.

begin;

-- One login per member. Deleting the login unlinks the member and keeps the row.
alter table public.members
  add column auth_user_id uuid,
  add constraint members_auth_user_id_key unique (auth_user_id),
  add constraint members_auth_user_id_fkey
    foreign key (auth_user_id) references auth.users (id) on delete set null;

-- Granted by hand only. Nobody is an admin by default.
alter table public.members
  add column is_admin boolean not null default false;

commit;

-- Verification: expect one row, with every value true.
select
  exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'members'
      and column_name = 'auth_user_id'
      and data_type = 'uuid' and is_nullable = 'YES' and column_default is null
  ) as auth_user_id_ok,
  exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'members'
      and column_name = 'is_admin'
      and data_type = 'boolean' and is_nullable = 'NO' and column_default = 'false'
  ) as is_admin_ok,
  exists (
    select 1 from pg_constraint
    where conrelid = 'public.members'::regclass
      and conname = 'members_auth_user_id_key'
      and pg_get_constraintdef(oid) = 'UNIQUE (auth_user_id)'
  ) as unique_ok,
  exists (
    select 1 from pg_constraint
    where conrelid = 'public.members'::regclass
      and conname = 'members_auth_user_id_fkey'
      and contype = 'f' and confrelid = 'auth.users'::regclass and confdeltype = 'n'
  ) as foreign_key_ok;
