-- Provider scoping + create_workspace + book_slot. Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'prov@test.invalid'),
  ('00000000-0000-0000-0000-0000000000c3', 'solo@test.invalid');
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'provider');
insert into public.providers(id, workspace_id, name, user_id) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'Me',    '00000000-0000-0000-0000-0000000000a2'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'Other', null);
insert into public.contacts(id, workspace_id, kind, name) values
  ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'parent',  'my-parent'),
  ('30000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'student', 'my-student'),
  ('30000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000a', 'parent',  'other-parent');
insert into public.slots(id, workspace_id, provider_id, subject_code, start_at, duration_min) values
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', 'math', now() + interval '2 day', 90),
  ('40000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000002', 'math', now() + interval '3 day', 60),
  ('40000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', 'math', now() + interval '4 day', 60);
insert into public.bookings(workspace_id, slot_id, provider_id, student_name, student_contact_id, parent_contact_id) values
  ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'kid1', '30000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000001'),
  ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002', 'kid2', null, '30000000-0000-0000-0000-000000000003');

set local role authenticated;

-- Provider: only their own customers + bookings, can note them, cannot note others.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  if (select count(*) from public.contacts) <> 2 then raise exception 'FAIL: provider should see 2 contacts, got %', (select count(*) from public.contacts); end if;
  if exists (select 1 from public.contacts where name = 'other-parent') then raise exception 'FAIL: provider sees other provider customer'; end if;
  if (select count(*) from public.bookings) <> 1 then raise exception 'FAIL: provider bookings'; end if;
  insert into public.activity(workspace_id, contact_id, body) values ('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-000000000001', 'ok note');
  begin
    insert into public.activity(workspace_id, contact_id, body) values ('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-000000000003', 'sneaky');
    raise exception 'FAIL: provider noted a stranger customer';
  exception when insufficient_privilege then null; end;
  -- 18 Dec: staff may edit the details of customers they serve (front_desk_role); a stranger's customer stays untouchable.
  update public.contacts set name = 'edited by tutor' where id = '30000000-0000-0000-0000-000000000001';
  if not exists (select 1 from public.contacts where name = 'edited by tutor') then raise exception 'FAIL: provider could not edit their own customer'; end if;
  update public.contacts set name = 'hacked' where id = '30000000-0000-0000-0000-000000000003';
  if exists (select 1 from public.contacts where name = 'hacked') then raise exception 'FAIL: provider edited a stranger customer'; end if;
end $$;

-- Owner still sees everything; book_slot fills provider/time and refuses a double-book.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ declare b uuid; r record; begin
  if (select count(*) from public.contacts) <> 3 or (select count(*) from public.bookings) <> 2 then raise exception 'FAIL: owner view'; end if;
  b := public.book_slot('40000000-0000-0000-0000-000000000003', 'kid3', 'Sec 1-2', 'centre');
  if b is null then raise exception 'FAIL: book_slot returned null on open slot'; end if;
  select * into r from public.bookings where id = b;
  if r.provider_id <> '20000000-0000-0000-0000-000000000001' or r.end_at - r.start_at <> interval '60 minutes'
    then raise exception 'FAIL: book_slot provider/time wrong'; end if;
  if public.book_slot('40000000-0000-0000-0000-000000000003', 'kid4', 'Sec 1-2', 'centre') is not null
    then raise exception 'FAIL: double-book allowed'; end if;
end $$;

-- create_workspace: solo gets owner membership + provider row + tuition subjects.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c3"}';
do $$ declare w uuid; begin
  w := public.create_workspace('Solo Tutor', 'solo', 'tuition');
  if (select role from public.members where workspace_id = w) <> 'owner' then raise exception 'FAIL: solo owner'; end if;
  if (select count(*) from public.providers where workspace_id = w and user_id = '00000000-0000-0000-0000-0000000000c3') <> 1
    then raise exception 'FAIL: solo provider row'; end if;
  if (select count(*) from public.subjects where workspace_id = w) <> 4 then raise exception 'FAIL: tuition subjects'; end if;
end $$;

reset role;
select 'PASS' as result;
rollback;
