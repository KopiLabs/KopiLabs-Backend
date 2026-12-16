-- Staff read their own business's "talk to staff" threads (for the dashboard), nobody else's, and cannot change them.
-- Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'a@test.test'), ('00000000-0000-0000-0000-0000000000a2', 'tutor@test.test'),
  ('00000000-0000-0000-0000-0000000000b1', 'b@test.test');
insert into public.workspaces(id, name, slug) values
  ('10000000-0000-0000-0000-00000000000a', 'A', 'biz-a'), ('10000000-0000-0000-0000-00000000000b', 'B', 'biz-b');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'provider'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');
insert into public.contacts(id, workspace_id, kind, name) values
  ('40000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mum A'),
  ('40000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'parent', 'Mum B');
insert into public.staff_threads(workspace_id, contact_id, status, reason, handed_off_at) values
  ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-00000000000a', 'staff', 'make-up lesson', now()),
  ('10000000-0000-0000-0000-00000000000b', '40000000-0000-0000-0000-00000000000b', 'staff', 'fees', now());

set local role authenticated;

-- the owner of A
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  if (select count(*) from public.staff_threads) <> 1 then raise exception 'FAIL: owner should see exactly their own thread'; end if;
  if exists (select 1 from public.staff_threads where workspace_id <> '10000000-0000-0000-0000-00000000000a')
    then raise exception 'FAIL: owner sees another business'; end if;
  begin update public.staff_threads set status = 'bot'; raise exception 'FAIL: staff changed a thread';
  exception when insufficient_privilege then null; end;
  begin delete from public.staff_threads; raise exception 'FAIL: staff deleted a thread';
  exception when insufficient_privilege then null; end;
  begin insert into public.staff_threads(workspace_id, contact_id) values ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-00000000000a');
    raise exception 'FAIL: staff created a thread';
  exception when insufficient_privilege then null; end;
end $$;

-- a tutor of A sees none
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  if exists (select 1 from public.staff_threads) then raise exception 'FAIL: a tutor sees threads'; end if;
end $$;

-- the owner of B sees only B
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$ begin
  if (select count(*) from public.staff_threads where reason = 'fees') <> 1 or (select count(*) from public.staff_threads) <> 1
    then raise exception 'FAIL: other owner view'; end if;
end $$;

-- signed out sees nothing
reset role;
set local role anon;
do $$ begin
  begin perform 1 from public.staff_threads; raise exception 'FAIL: signed-out visitor can read threads';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
