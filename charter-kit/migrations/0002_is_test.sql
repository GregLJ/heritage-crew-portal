-- 0002_is_test.sql
-- Marks development/test member rows so they can be excluded from rosters and
-- reports. Written to match the live database as of 2027-01-01.
alter table public.members
  add column is_test boolean not null default false;

comment on column public.members.is_test is
  'Development/test record. Excluded from roster lists and reports unless explicitly requested.';
-- Applied by hand in the Supabase SQL editor before the S12 routes are used.
