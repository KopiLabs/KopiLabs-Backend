-- front_desk_role: the new role sees and edits customers and bookings but cannot delete them or touch settings; staff
-- (provider) may edit only the customers they serve and never the chat link; add_member accepts front_desk; another
-- business's people stay out. Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'front-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a3', 'tutor-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a4', 'admin-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'front-b@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a5', 'new-front@test.invalid');
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'front_desk'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a3', 'provider'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a4', 'admin'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'front_desk');
insert into public.providers(id, workspace_id, name, user_id) values
  ('20000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Tutor A', '00000000-0000-0000-0000-0000000000a3'),
  ('20000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000a', 'Other tutor', null);
insert into public.contacts(id, workspace_id, kind, name, phone, channel, chat_id) values
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mine', '81110001', 'telegram', '111'),
  ('40000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'parent', 'Not mine', '81110002', 'telegram', '222'),
  ('40000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000b', 'parent', 'B customer', '81110003', null, null);
insert into public.bookings(id, workspace_id, provider_id, parent_contact_id, student_name, start_at, end_at) values
  ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000a',
   '40000000-0000-0000-0000-000000000001', 'k', '2027-01-04 02:00+00', '2027-01-04 03:00+00'),
  ('30000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000b',
   '40000000-0000-0000-0000-000000000002', 'k', '2027-01-04 04:00+00', '2027-01-04 05:00+00');

-- Front desk of A.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$
declare n int;
begin
  if (select count(*) from public.contacts) <> 2 then raise exception 'FAIL: front desk should see A''s 2 customers only'; end if;
  if (select count(*) from public.bookings) <> 2 then raise exception 'FAIL: front desk should see all of A''s bookings'; end if;
  update public.contacts set phone = '89990000' where id = '40000000-0000-0000-0000-000000000002';
  if not found then raise exception 'FAIL: front desk could not edit a customer'; end if;
  insert into public.contacts(workspace_id, kind, name) values ('10000000-0000-0000-0000-00000000000a', 'parent', 'Walk-in');
  update public.bookings set status = 'attended' where id = '30000000-0000-0000-0000-000000000002';
  if not found then raise exception 'FAIL: front desk could not update a booking'; end if;
  insert into public.activity(workspace_id, contact_id, body) values
    ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000002', 'note');
  begin
    insert into public.activity(workspace_id, contact_id, body) values
      ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000003', 'wrong business');
    raise exception 'FAIL: front desk noted another business''s customer';
  exception when insufficient_privilege then null; end;
  delete from public.contacts where id = '40000000-0000-0000-0000-000000000002';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: front desk deleted a customer'; end if;
  begin
    update public.contacts set chat_id = '999' where id = '40000000-0000-0000-0000-000000000002';
    raise exception 'FAIL: front desk changed a chat link';
  exception when raise_exception then
    if sqlerrm like 'FAIL%' then raise; end if;
  end;
  update public.workspaces set name = 'Hacked' where id = '10000000-0000-0000-0000-00000000000a';
  if (select name from public.workspaces where id = '10000000-0000-0000-0000-00000000000a') = 'Hacked' then
    raise exception 'FAIL: front desk renamed the business';
  end if;
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000a', 'new-front@test.invalid', 'front_desk');
    raise exception 'FAIL: front desk added a member';
  exception when raise_exception then
    if sqlerrm like 'FAIL%' then raise; end if;
  end;
end $$;

-- Staff (provider): edits only the customer they serve; never the chat link.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a3"}';
do $$
begin
  if (select count(*) from public.contacts) <> 1 then raise exception 'FAIL: staff should see only their own customer'; end if;
  update public.contacts set name = 'Mine renamed', phone = '81119999' where id = '40000000-0000-0000-0000-000000000001';
  if not found then raise exception 'FAIL: staff could not edit their own customer'; end if;
  update public.contacts set name = 'x' where id = '40000000-0000-0000-0000-000000000002';
  if found then raise exception 'FAIL: staff edited someone else''s customer'; end if;
  begin
    update public.contacts set chat_id = '999' where id = '40000000-0000-0000-0000-000000000001';
    raise exception 'FAIL: staff changed a chat link';
  exception when raise_exception then
    if sqlerrm like 'FAIL%' then raise; end if;
  end;
  delete from public.contacts where id = '40000000-0000-0000-0000-000000000001';
  if (select count(*) from public.contacts) <> 1 then raise exception 'FAIL: staff deleted a customer'; end if;
end $$;

-- Front desk of B sees nothing of A.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$
begin
  if (select count(*) from public.contacts) <> 1 then raise exception 'FAIL: B''s front desk saw A''s customers'; end if;
  update public.contacts set name = 'x' where id = '40000000-0000-0000-0000-000000000001';
  if found then raise exception 'FAIL: B''s front desk edited A''s customer'; end if;
end $$;

-- Admin of A can add a front desk; a made-up role is refused.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a4"}';
do $$
begin
  if public.add_member('10000000-0000-0000-0000-00000000000a', 'new-front@test.invalid', 'front_desk') <> 'added' then
    raise exception 'FAIL: admin could not add a front desk';
  end if;
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000a', 'new-front@test.invalid', 'boss');
    raise exception 'FAIL: a made-up role was accepted';
  exception when raise_exception then
    if sqlerrm like 'FAIL%' then raise; end if;
  end;
  update public.contacts set chat_id = '555' where id = '40000000-0000-0000-0000-000000000001';
  if not found then raise exception 'FAIL: admin could no longer change a chat link'; end if;
end $$;
reset role;

select 'PASS' as result;
rollback;
