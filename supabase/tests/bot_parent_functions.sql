-- Parent-side bot functions: contacts, consent, services, times, booking, my bookings, cancel/reschedule,
-- leads, notify targets, and isolation between two businesses. Rolls back; "PASS" = all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'PA'),
  ('20000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'PB');
insert into public.services(id, workspace_id, name, duration_min) values
  ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Lesson A', 60),
  ('50000000-0000-0000-0000-0000000000a0', '10000000-0000-0000-0000-00000000000a', 'Old service', 60),
  ('50000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'Lesson B', 60);
update public.services set active = false where name = 'Old service';
insert into public.provider_services values
  ('20000000-0000-0000-0000-00000000000a', '50000000-0000-0000-0000-00000000000a'),
  ('20000000-0000-0000-0000-00000000000b', '50000000-0000-0000-0000-00000000000b');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a'::uuid, '20000000-0000-0000-0000-00000000000a'::uuid, w, '09:00'::time, '12:00'::time from generate_series(0, 6) w
  union all
  select '10000000-0000-0000-0000-00000000000b'::uuid, '20000000-0000-0000-0000-00000000000b'::uuid, w, '09:00'::time, '12:00'::time from generate_series(0, 6) w;

create function pg_temp.at(day date, t time) returns timestamptz language sql as $$
  select (day + t) at time zone 'Asia/Singapore' $$;

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        sa uuid := '50000000-0000-0000-0000-00000000000a'; sb uuid := '50000000-0000-0000-0000-00000000000b';
        pa uuid := '20000000-0000-0000-0000-00000000000a'; pb uuid := '20000000-0000-0000-0000-00000000000b';
        d date := current_date + 14;
        p1 uuid; p1b uuid; p2 uuid; bk uuid; bk2 uuid; near uuid; r text; t timestamptz; n int; l uuid; ts timestamptz;
begin
  -- Contacts: same chat = same contact; placeholder name filled once; other business = separate contact.
  p1 := public.bot_get_or_create_contact(wa, 'telegram', '111');
  if public.bot_get_or_create_contact(wa, 'telegram', '111', 'Mrs Lee', '+65 9123 4567') <> p1 then raise exception 'FAIL: contact not reused'; end if;
  if (select name || '|' || phone from public.contacts where id = p1) <> 'Mrs Lee|+65 9123 4567' then raise exception 'FAIL: placeholder not filled'; end if;
  perform public.bot_get_or_create_contact(wa, 'telegram', '111', 'Someone Else', '+65 0000');
  if (select name from public.contacts where id = p1) <> 'Mrs Lee' then raise exception 'FAIL: name overwritten'; end if;
  p1b := public.bot_get_or_create_contact(wb, 'telegram', '111');
  if p1b = p1 then raise exception 'FAIL: contact shared across businesses'; end if;
  p2 := public.bot_get_or_create_contact(wa, 'telegram', '222', 'Mr Rahman');
  begin perform public.bot_get_or_create_contact(gen_random_uuid(), 'telegram', '1'); raise exception 'FAIL: unknown workspace accepted';
  exception when raise_exception then if sqlerrm not like 'Unknown workspace%' then raise; end if; end;

  -- Consent is recorded once and keeps the first timestamp; another business's contact is untouched.
  perform public.bot_record_consent(wa, p1);
  ts := (select consent_at from public.contacts where id = p1);
  if ts is null then raise exception 'FAIL: consent not recorded'; end if;
  perform public.bot_record_consent(wa, p1);
  if (select consent_at from public.contacts where id = p1) <> ts then raise exception 'FAIL: consent timestamp changed'; end if;
  perform public.bot_record_consent(wb, p1);   -- wrong workspace for this contact
  if (select consent_at from public.contacts where id = p1b) is not null then raise exception 'FAIL: consent leaked to other business'; end if;

  -- Services / providers / times only for the right business.
  if (select count(*) from public.bot_list_services(wa)) <> 1 or (select name from public.bot_list_services(wa)) <> 'Lesson A'
    then raise exception 'FAIL: services (inactive/other business leaked)'; end if;
  if (select count(*) from public.bot_list_providers(wa, sa)) <> 1 then raise exception 'FAIL: providers'; end if;
  if (select count(*) from public.bot_list_providers(wa, sb)) <> 0 then raise exception 'FAIL: other business providers leaked'; end if;
  if (select count(*) from public.bot_available_times(wa, sa, d, d)) <> 3 then raise exception 'FAIL: available times'; end if;
  if (select count(*) from public.bot_available_times(wa, sb, d, d)) <> 0 then raise exception 'FAIL: other business times leaked'; end if;

  -- Booking.
  perform public.bot_record_consent(wa, p2);
  bk := public.bot_book(wa, p1, sa, pa, pg_temp.at(d, '10:00'), 'Ethan', 'Sec 1-2');
  if bk is null then raise exception 'FAIL: bot_book refused a free time'; end if;
  select b.source, b.parent_contact_id, b.student_contact_id into r, p1b, near from public.bookings b where b.id = bk;  -- p1b/near reused as scratch
  if r <> 'bot' or p1b <> p1 then raise exception 'FAIL: booking source/parent'; end if;
  if (select parent_id from public.contacts where id = near) <> p1 or (select kind from public.contacts where id = near) <> 'student'
    then raise exception 'FAIL: student contact not linked to parent'; end if;
  if public.bot_book(wa, p2, sa, pa, pg_temp.at(d, '10:00'), 'Aisyah') is not null then raise exception 'FAIL: double-book via bot'; end if;
  bk2 := public.bot_book(wa, p1, sa, pa, pg_temp.at(d, '11:00'), 'ethan');         -- same child, different case
  if (select count(*) from public.contacts where kind = 'student' and parent_id = p1) <> 1 then raise exception 'FAIL: duplicate student contact'; end if;
  if public.bot_book(wa, p1, sb, pa, pg_temp.at(d, '09:00'), 'Ethan') is not null then raise exception 'FAIL: other business service booked'; end if;
  if public.bot_book(wa, p1, sa, pb, pg_temp.at(d, '09:00'), 'Ethan') is not null then raise exception 'FAIL: other business provider booked'; end if;
  begin perform public.bot_book(wa, (select id from public.contacts where workspace_id = wb limit 1), sa, pa, pg_temp.at(d, '09:00'), 'X'); raise exception 'FAIL: foreign contact accepted';
  exception when raise_exception then if sqlerrm not like 'Unknown contact%' then raise; end if; end;
  -- A blank student name means "the booker"; a contact whose name is still unknown cannot do that.
  perform public.bot_record_consent(wa, public.bot_get_or_create_contact(wa, 'telegram', 'nameless-chat'));
  begin perform public.bot_book(wa, public.bot_get_or_create_contact(wa, 'telegram', 'nameless-chat'), sa, pa, pg_temp.at(d, '09:00'), '   '); raise exception 'FAIL: nameless self booking accepted';
  exception when raise_exception then if sqlerrm not like 'Your name%' then raise; end if; end;

  -- My bookings: only mine, soonest first.
  if (select count(*) from public.bot_my_bookings(wa, p1)) <> 2 then raise exception 'FAIL: my bookings'; end if;
  if (select service_name from public.bot_my_bookings(wa, p1) order by start_at limit 1) <> 'Lesson A' then raise exception 'FAIL: booking details'; end if;
  if (select count(*) from public.bot_my_bookings(wa, p2)) <> 0 then raise exception 'FAIL: saw someone else''s bookings'; end if;

  -- Cancel / reschedule: ownership, 24h cut-off, free time.
  if public.bot_cancel(wa, p2, bk) <> 'not_found' then raise exception 'FAIL: cancelled someone else''s booking'; end if;
  if public.bot_reschedule(wa, p2, bk, pg_temp.at(d, '09:00')) <> 'not_found' then raise exception 'FAIL: moved someone else''s booking'; end if;
  if public.bot_reschedule(wa, p1, bk, pg_temp.at(d, '11:00')) <> 'unavailable' then raise exception 'FAIL: moved onto a taken time'; end if;
  if public.bot_reschedule(wa, p1, bk, pg_temp.at(d, '09:00')) <> 'rescheduled' then raise exception 'FAIL: reschedule'; end if;
  if public.bot_cancel(wa, p1, bk) <> 'cancelled' then raise exception 'FAIL: cancel'; end if;
  insert into public.bookings(workspace_id, provider_id, service_id, student_name, start_at, end_at, parent_contact_id)
    values (wa, pa, sa, 'Soon', now() + interval '5 hours', now() + interval '6 hours', p1) returning id into near;
  if public.bot_cancel(wa, p1, near) <> 'too_late' then raise exception 'FAIL: cut-off not enforced for parents'; end if;

  -- Trial lead.
  l := public.bot_create_lead(wa, p1, 'Mrs Lee', 'Chloe', '+65 9123 4567', 'P4-P6', 'math', 'Saturday');
  if (select source || '|' || stage || '|' || contact_id::text from public.leads where id = l) <> 'bot|new|' || p1::text then raise exception 'FAIL: lead fields'; end if;
  begin perform public.bot_create_lead(wa, p1, '  ', 'Chloe', '+65 1'); raise exception 'FAIL: lead without parent name';
  exception when raise_exception then if sqlerrm not like 'Parent name and phone%' then raise; end if; end;
  begin perform public.bot_create_lead(wb, p1, 'Mrs Lee', 'Chloe', '+65 1'); raise exception 'FAIL: lead with foreign contact';
  exception when raise_exception then if sqlerrm not like 'Unknown contact%' then raise; end if; end;
end $$;
reset role;

-- Notify targets: admin chats of that business only (needs a channel + links, set up as table owner).
insert into public.channels(id, workspace_id, type, external_id) values ('30000000-0000-0000-0000-000000000009', null, 'telegram', '900');
insert into public.chat_links(channel_id, chat_id, workspace_id, role, is_current) values
  ('30000000-0000-0000-0000-000000000009', 'admin-chat', '10000000-0000-0000-0000-00000000000a', 'admin', true),
  ('30000000-0000-0000-0000-000000000009', 'parent-chat', '10000000-0000-0000-0000-00000000000a', 'parent', false),
  ('30000000-0000-0000-0000-000000000009', 'other-admin', '10000000-0000-0000-0000-00000000000b', 'admin', false);
set local role service_role;
do $$ begin
  if (select count(*) from public.bot_notify_targets('10000000-0000-0000-0000-00000000000a')) <> 1
     or (select chat_id from public.bot_notify_targets('10000000-0000-0000-0000-00000000000a')) <> 'admin-chat'
    then raise exception 'FAIL: notify targets'; end if;
end $$;
reset role;

-- Signed-in browser users cannot call any bot function.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.bot_list_services('10000000-0000-0000-0000-00000000000a'); raise exception 'FAIL: signed-in user called a bot function';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
