-- 0002_is_test.sql
-- Marks development/test member rows so they can be excluded from rosters and
-- reports. Written to match the live database as of 2027-01-01.

begin;

alter table public.members
  add column is_test boolean not null default false;

comment on column public.members.is_test is
  'Development/test record. Excluded from roster lists and reports unless explicitly requested.';

commit;

-- Applied by hand in the Supabase SQL editor before the S12 routes are used.

-- Verification: expect one row: is_test, boolean, NO, false.
select column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public' and table_name = 'members'
  and column_name = 'is_test';
