-- Staff add a booking from the dashboard: finds or creates the client by phone (including clients already on the bot),
-- books through the normal rules, alerts fire, owners/admins and a provider (own calendar only) may, nobody else may.
-- Rolls back; "PASS" means all held. Times are Asia/Singapore.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@test.test'), ('00000000-0000-0000-0000-0000000000a2', 'tan@test.test'),
  ('00000000-0000-0000-0000-0000000000b1', 'other@test.test');
insert into public.workspaces(id, name, slug) values
  ('10000000-0000-0000-0000-00000000000a', 'Studio A', 'studio-a'), ('10000000-0000-0000-0000-00000000000b', 'Studio B', 'studio-b');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'provider'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');
insert into public.providers(id, workspace_id, name, user_id) values
  ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Tan', '00000000-0000-0000-0000-0000000000a2'),
  ('20000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'Lim', null),
  ('20000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'B', null);
insert into public.services(id, workspace_id, name, duration_min) values
  ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Cut', 60),
  ('50000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'Other', 60);
insert into public.provider_services values
  ('20000000-0000-0000-0000-0000000000a1', '50000000-0000-0000-0000-00000000000a'),
  ('20000000-0000-0000-0000-0000000000a2', '50000000-0000-0000-0000-00000000000a'),
  ('20000000-0000-0000-0000-0000000000b1', '50000000-0000-0000-0000-00000000000b');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select p.workspace_id, p.id, w, '09:00'::time, '12:00'::time from public.providers p cross join generate_series(0, 6) w;
-- a client who is already on the bot
insert into public.contacts(id, workspace_id, kind, name, phone, channel, chat_id) values
  ('40000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mrs Bot', '+65 8888 1111', 'telegram', '777');
create function pg_temp.at(day date, t time) returns timestamptz language sql as $$ select (day + t) at time zone 'Asia/Singapore' $$;

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; sa uuid := '50000000-0000-0000-0000-00000000000a';
        t1 uuid := '20000000-0000-0000-0000-0000000000a1'; t2 uuid := '20000000-0000-0000-0000-0000000000a2';
        d date := current_date + 14; r record; b1 uuid;
begin
  -- owner books a brand-new client (not on the bot)
  select * into r from public.staff_book(wa, sa, t2, pg_temp.at(d, '09:00'), 'Jane Doe', '9123 4567', 'jane@x.com');
  if r.booking_id is null or r.client_on_bot then raise exception 'FAIL: new client booking'; end if;
  b1 := r.booking_id;
  if (select source from public.bookings where id = b1) <> 'crm' then raise exception 'FAIL: source'; end if;
  if (select student_name from public.bookings where id = b1) <> 'Jane Doe' then raise exception 'FAIL: blank student name should be the booker'; end if;
  if (select count(*) from public.contacts where workspace_id = wa and phone_key = '91234567' and kind = 'parent') <> 1 then raise exception 'FAIL: contact'; end if;

  -- same phone again, different formatting: reuses the same person
  select * into r from public.staff_book(wa, sa, t2, pg_temp.at(d, '10:00'), 'Jane D', '+65 9123-4567');
  if r.booking_id is null then raise exception 'FAIL: second booking'; end if;
  if (select count(*) from public.contacts where workspace_id = wa and phone_key = '91234567' and kind = 'parent') <> 1 then raise exception 'FAIL: duplicate contact'; end if;
  if (select count(distinct parent_contact_id) from public.bookings where start_at in (pg_temp.at(d, '09:00'), pg_temp.at(d, '10:00')) and provider_id = t2) <> 1
    then raise exception 'FAIL: both bookings should belong to one client'; end if;

  -- a client already on the bot is reused and reported as reachable; the client gets a notification
  select * into r from public.staff_book(wa, sa, t2, pg_temp.at(d, '11:00'), 'Mrs Bot', '88881111');
  if r.booking_id is null or not r.client_on_bot then raise exception 'FAIL: bot client'; end if;
  if (select parent_contact_id from public.bookings where id = r.booking_id) <> '40000000-0000-0000-0000-0000000000a1' then raise exception 'FAIL: bot client not reused'; end if;

  -- time already taken: no rows
  if exists (select 1 from public.staff_book(wa, sa, t2, pg_temp.at(d, '09:00'), 'Someone', '90000001')) then raise exception 'FAIL: double booking'; end if;
  -- a time that is not offered (outside hours): no rows
  if exists (select 1 from public.staff_book(wa, sa, t1, pg_temp.at(d, '20:00'), 'Someone', '90000001')) then raise exception 'FAIL: outside hours'; end if;
  -- another business's service: no rows
  if exists (select 1 from public.staff_book(wa, '50000000-0000-0000-0000-00000000000b', t1, pg_temp.at(d, '09:00'), 'Someone', '90000001')) then raise exception 'FAIL: foreign service'; end if;

  -- bad input refused
  begin perform * from public.staff_book(wa, sa, t1, pg_temp.at(d, '09:00'), '  ', '90000001'); raise exception 'FAIL: blank name';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform * from public.staff_book(wa, sa, t1, pg_temp.at(d, '09:00'), 'X', '12'); raise exception 'FAIL: bad phone';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform * from public.staff_book(wa, sa, t1, pg_temp.at(d, '09:00'), 'X', null, 'not-an-email'); raise exception 'FAIL: bad email';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;

  -- no phone: still works, same name is reused
  perform * from public.staff_book(wa, sa, t1, pg_temp.at(d, '09:00'), 'Walk In');
  perform * from public.staff_book(wa, sa, t1, pg_temp.at(d, '10:00'), 'walk in');
  if (select count(*) from public.contacts where workspace_id = wa and kind = 'parent' and lower(name) = 'walk in') <> 1 then raise exception 'FAIL: nameless-phone duplicate'; end if;
end $$;

-- the provider Tan: own calendar yes, Lim's calendar no
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; sa uuid := '50000000-0000-0000-0000-00000000000a';
        t1 uuid := '20000000-0000-0000-0000-0000000000a1'; t2 uuid := '20000000-0000-0000-0000-0000000000a2'; d date := current_date + 15;
begin
  if not exists (select 1 from public.staff_book(wa, sa, t1, pg_temp.at(d, '09:00'), 'Own Client', '90000002')) then raise exception 'FAIL: provider own calendar'; end if;
  begin perform * from public.staff_book(wa, sa, t2, pg_temp.at(d, '09:00'), 'Nope', '90000003'); raise exception 'FAIL: provider booked into another calendar';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  -- the older entry point obeys the same rule
  begin perform public.book_service(sa, t2, pg_temp.at(d, '10:00'), 'Nope'); raise exception 'FAIL: book_service for another provider';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;

-- the owner of the other business cannot book into this one
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$ begin
  begin perform * from public.staff_book('10000000-0000-0000-0000-00000000000a', '50000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-0000000000a1',
        (current_date + 16 + time '09:00') at time zone 'Asia/Singapore', 'Intruder', '90000004'); raise exception 'FAIL: another business booked in';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;

-- signed-out visitors cannot call it at all
reset role;
set local role anon;
do $$ begin
  begin perform * from public.staff_book('10000000-0000-0000-0000-00000000000a', '50000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-0000000000a1',
        now() + interval '20 days', 'Anon', '90000005'); raise exception 'FAIL: anon booked';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- alerts: the client who is on the bot was told, and the staff chat was alerted (notifications are service-role only)
do $$ begin
  if (select count(*) from public.notifications where kind = 'booking_created' and audience = 'parent' and contact_id = '40000000-0000-0000-0000-0000000000a1') <> 1
    then raise exception 'FAIL: bot client not notified'; end if;
  if not exists (select 1 from public.notifications where kind = 'booking_created' and audience = 'admin' and (payload->>'actor') = 'staff')
    then raise exception 'FAIL: staff chat alert'; end if;
end $$;

select 'PASS' as result;
rollback;
