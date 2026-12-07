-- Adults book for themselves: blank student name = the booker. Bot and web. Rolls back; "PASS" means all held.
begin;
insert into public.workspaces(id, name, slug) values ('10000000-0000-0000-0000-00000000000a', 'A', 'biz-a');
insert into public.providers(id, workspace_id, name) values ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Mr Lim');
insert into public.services(id, workspace_id, name, duration_min) values ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Calculus', 60);
insert into public.provider_services values ('20000000-0000-0000-0000-0000000000a1', '50000000-0000-0000-0000-00000000000a');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a'::uuid, '20000000-0000-0000-0000-0000000000a1'::uuid, w, '09:00'::time, '12:00'::time from generate_series(0, 6) w;
insert into public.channels(id, workspace_id, type, external_id) values ('30000000-0000-0000-0000-000000000009', null, 'telegram', '900');
create function pg_temp.at(day date, t time) returns timestamptz language sql as $$ select (day + t) at time zone 'Asia/Singapore' $$;

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; sa uuid := '50000000-0000-0000-0000-00000000000a'; t1 uuid := '20000000-0000-0000-0000-0000000000a1';
        d date := current_date + 14; r record; c1 uuid; c2 uuid; b uuid;
begin
  -- Bot, name known: blank student name books under the contact's own name.
  c1 := public.bot_get_or_create_contact(wa, 'telegram', 'tg1', 'Aisha Rahman');
  perform public.bot_record_consent(wa, c1);
  b := public.bot_book(wa, c1, sa, t1, pg_temp.at(d, '09:00'), '');
  if b is null or (select student_name from public.bookings where id = b) <> 'Aisha Rahman' then raise exception 'FAIL: bot self booking name'; end if;
  if (select count(*) from public.bot_my_bookings(wa, c1)) <> 1 then raise exception 'FAIL: bot self booking not listed'; end if;
  -- Same person again: the student record is reused, not duplicated.
  b := public.bot_book(wa, c1, sa, t1, pg_temp.at(d, '10:00'), '   ');
  if (select count(*) from public.contacts where kind = 'student' and parent_id = c1) <> 1 then raise exception 'FAIL: duplicate self student'; end if;
  -- An explicit child name still works for the same contact.
  b := public.bot_book(wa, c1, sa, t1, pg_temp.at(d, '11:00'), 'Little Aisha');
  if (select student_name from public.bookings where id = b) <> 'Little Aisha' then raise exception 'FAIL: explicit student name'; end if;

  -- Bot, name unknown (placeholder): refuse with a clear message.
  c2 := public.bot_get_or_create_contact(wa, 'telegram', 'tg2');
  perform public.bot_record_consent(wa, c2);
  begin perform public.bot_book(wa, c2, sa, t1, pg_temp.at(d + 1, '09:00'), ''); raise exception 'FAIL: nameless self booking accepted';
  exception when raise_exception then if sqlerrm <> 'Your name is required' then raise; end if; end;

  -- Web: blank student name -> the booker is the student; explicit child name still works.
  select * into r from public.web_book(wa, sa, pg_temp.at(d + 1, '09:00'), t1, 'Wei Jie Tan', '+65 9123 4567', null, '', 'Uni Y1', 'centre', true);
  if r.booking_id is null or (select student_name from public.bookings where id = r.booking_id) <> 'Wei Jie Tan' then raise exception 'FAIL: web self booking name'; end if;
  select * into r from public.web_book(wa, sa, pg_temp.at(d + 1, '10:00'), t1, 'Wei Jie Tan', '91234567', null, null, '', 'centre', true);
  if (select count(*) from public.contacts where kind = 'student' and name = 'Wei Jie Tan') <> 1 then raise exception 'FAIL: web duplicate self student'; end if;
  select * into r from public.web_book(wa, sa, pg_temp.at(d + 1, '11:00'), t1, 'Mrs Lee', '81234567', null, 'Ethan', '', 'centre', true);
  if (select student_name from public.bookings where id = r.booking_id) <> 'Ethan' then raise exception 'FAIL: web explicit child'; end if;
  begin perform * from public.web_book(wa, sa, pg_temp.at(d + 2, '09:00'), t1, '', '91234567', null, '', '', 'centre', true); raise exception 'FAIL: nameless web booking accepted';
  exception when raise_exception then if sqlerrm <> 'Parent name is required' then raise; end if; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
