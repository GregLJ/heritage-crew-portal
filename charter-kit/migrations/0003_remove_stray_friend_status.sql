-- 0003_remove_stray_friend_status.sql
-- Removes a stray 'Friend' row (id 7) created while adding the Friend-of
-- status. The real status is 'Friend of' (id 6). Applied by hand 2027-01-01.
begin;
delete from public.patch_status where id = 7 and name = 'Friend';
commit;
-- Verification: expect six rows, no 'Friend', 'Friend of' present.
select id, name, rank_order, is_active from public.patch_status order by rank_order;
