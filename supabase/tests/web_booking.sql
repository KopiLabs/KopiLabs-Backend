-- Public booking page backend: business lookup, "anyone" times, booking with consent, phone matching, privacy of bot users,
-- alerts, access. Rolls back; "PASS" means all held. Times are Asia/Singapore.
begin;
insert into public.workspaces(id, name, slug, labels, settings) values
  ('10000000-0000-0000-0000-00000000000a', 'Bright Minds', 'bright-minds', '{"provider":"Tutor","contact":"Student","booking":"Lesson"}',
   '{"levels":["P1-P3","JC"],"cancel_cutoff_hours":24}'),
  ('10000000-0000-0000-0000-00000000000b', 'Other Biz', 'other-biz', '{}', '{}');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Ms Tan'),
  ('20000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'Mr Lim'),
  ('20000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'B Tutor');
insert into public.services(id, workspace_id, name, duration_min) values
  ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Maths', 60),
  ('50000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'Other', 60);
insert into public.provider_services values
  ('20000000-0000-0000-0000-0000000000a1', '50000000-0000-0000-0000-00000000000a'),
  ('20000000-0000-0000-0000-0000000000a2', '50000000-0000-0000-0000-00000000000a'),
  ('20000000-0000-0000-0000-0000000000b1', '50000000-0000-0000-0000-00000000000b');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select p.workspace_id, p.id, w, '09:00'::time, '12:00'::time from public.providers p cross join generate_series(0, 6) w;
insert into public.channels(id, workspace_id, type, external_id) values ('30000000-0000-0000-0000-000000000009', null, 'telegram', '900');
insert into public.chat_links(channel_id, chat_id, workspace_id, role, is_current, provider_id) values
  ('30000000-0000-0000-0000-000000000009', 'adm', '10000000-0000-0000-0000-00000000000a', 'admin', true, null),
  ('30000000-0000-0000-0000-000000000009', 'tut', '10000000-0000-0000-0000-00000000000a', 'tutor', true, '20000000-0000-0000-0000-0000000000a1');
create function pg_temp.at(day date, t time) returns timestamptz language sql as $$ select (day + t) at time zone 'Asia/Singapore' $$;

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        sa uuid := '50000000-0000-0000-0000-00000000000a'; sb uuid := '50000000-0000-0000-0000-00000000000b';
        t1 uuid := '20000000-0000-0000-0000-0000000000a1'; t2 uuid := '20000000-0000-0000-0000-0000000000a2'; tb uuid := '20000000-0000-0000-0000-0000000000b1';
        d date := current_date + 14; r record; bot_contact uuid; n int; web_parent uuid;
begin
  -- Phone keys.
  if public.phone_key('+65 9123 4567') <> '91234567' or public.phone_key('(65) 91234567') <> '91234567' or public.phone_key('9123-4567') <> '91234567'
     or public.phone_key(null) <> '' then raise exception 'FAIL: phone_key'; end if;

  -- Business lookup by handle, nothing private in the columns.
  select * into r from public.web_get_business(' Bright-Minds ');
  if r.workspace_id <> wa or r.name <> 'Bright Minds' or r.cancel_cutoff_hours <> 24 or r.levels->>0 <> 'P1-P3' or r.labels->>'provider' <> 'Tutor'
    then raise exception 'FAIL: business lookup'; end if;
  if exists (select 1 from public.web_get_business('nope')) then raise exception 'FAIL: unknown handle found'; end if;

  -- Times: "anyone" = one row per start with the number of tutors free; a chosen tutor = that tutor's own times.
  if (select count(*) from public.web_available_times(wa, sa, d, d)) <> 3 or (select min(tutors_free) from public.web_available_times(wa, sa, d, d)) <> 2
    then raise exception 'FAIL: anyone times'; end if;
  if (select count(*) from public.web_available_times(wa, sa, d, d, t1)) <> 3 or exists (select 1 from public.web_available_times(wa, sa, d, d, t1) where provider_id <> t1)
    then raise exception 'FAIL: tutor times'; end if;
  if exists (select 1 from public.web_available_times(wa, sb, d, d)) then raise exception 'FAIL: other business times leaked'; end if;

  -- Validation.
  begin perform public.web_book(wa, sa, pg_temp.at(d, '10:00'), t1, 'Mrs Lee', '+65 9123 4567', null, 'Ethan', 'JC', 'centre', false); raise exception 'FAIL: booked without consent';
  exception when raise_exception then if sqlerrm not like 'Consent is required%' then raise; end if; end;
  begin perform public.web_book(wa, sa, pg_temp.at(d, '10:00'), t1, '  ', '+65 9123 4567', null, 'Ethan', 'JC', 'centre', true); raise exception 'FAIL: blank parent';
  exception when raise_exception then if sqlerrm not like 'Parent name%' then raise; end if; end;
  begin perform public.web_book(wa, sa, pg_temp.at(d, '10:00'), t1, 'Mrs Lee', '123', null, 'Ethan', 'JC', 'centre', true); raise exception 'FAIL: bad phone';
  exception when raise_exception then if sqlerrm not like 'A valid phone%' then raise; end if; end;
  begin perform public.web_book(wa, sa, pg_temp.at(d, '10:00'), t1, 'Mrs Lee', '+65 9123 4567', 'not-an-email', 'Ethan', 'JC', 'centre', true); raise exception 'FAIL: bad email';
  exception when raise_exception then if sqlerrm not like 'Email looks wrong%' then raise; end if; end;

  -- A normal booking with a chosen tutor.
  delete from public.notifications;
  select * into r from public.web_book(wa, sa, pg_temp.at(d, '10:00'), t1, 'Mrs Lee', '+65 9123 4567', 'lee@example.com', 'Ethan', 'JC', 'centre', true);
  if r.booking_id is null or r.provider_name <> 'Ms Tan' then raise exception 'FAIL: web booking'; end if;
  if (select source from public.bookings where id = r.booking_id) <> 'web' then raise exception 'FAIL: source'; end if;
  select id into web_parent from public.contacts where workspace_id = wa and kind = 'parent' and channel = 'web';
  if (select consent_at is not null and chat_id is null and email = 'lee@example.com' from public.contacts where id = web_parent) is not true then raise exception 'FAIL: web contact'; end if;
  if (select count(*) from public.contacts where kind = 'student' and parent_id = web_parent and name = 'Ethan') <> 1 then raise exception 'FAIL: student contact'; end if;
  -- Alerts: admin + that tutor hear; the parent has no chat and is the actor anyway.
  if (select array_agg(chat_id order by chat_id) from public.bot_pending_notifications() where kind = 'booking_created') <> array['adm','tut'] then raise exception 'FAIL: web booking alerts'; end if;

  -- Same person again, number written differently: same parent contact, same child, no duplicates.
  select * into r from public.web_book(wa, sa, pg_temp.at(d, '11:00'), t1, 'Mrs Lee', '91234567', null, 'ethan', 'JC', 'centre', true);
  if r.booking_id is null then raise exception 'FAIL: second booking'; end if;
  if (select count(*) from public.contacts where workspace_id = wa and kind = 'parent') <> 1 or (select count(*) from public.contacts where kind = 'student') <> 1
    then raise exception 'FAIL: duplicate contacts for the same phone'; end if;

  -- Taken time or foreign ids: no rows, nothing else touched.
  if exists (select 1 from public.web_book(wa, sa, pg_temp.at(d, '10:00'), t1, 'Mr Rahman', '+65 8000 1111', null, 'Aisyah', '', 'centre', true)) then raise exception 'FAIL: double-booked'; end if;
  if exists (select 1 from public.web_book(wa, sb, pg_temp.at(d, '09:00'), t1, 'Mr Rahman', '+65 8000 1111', null, 'Aisyah', '', 'centre', true)) then raise exception 'FAIL: other business service'; end if;
  if exists (select 1 from public.web_book(wa, sa, pg_temp.at(d, '09:00'), tb, 'Mr Rahman', '+65 8000 1111', null, 'Aisyah', '', 'centre', true)) then raise exception 'FAIL: other business tutor'; end if;

  -- "Anyone": at 09:00 both tutors are free; Ms Tan already has 2 lessons that day, so Mr Lim gets it.
  select * into r from public.web_book(wa, sa, pg_temp.at(d, '09:00'), null, 'Mr Rahman', '+65 8000 1111', null, 'Aisyah', '', 'centre', true);
  if r.provider_id <> t2 then raise exception 'FAIL: anyone should pick the less busy tutor, got %', r.provider_name; end if;
  -- ... and with only one tutor free, anyone picks that one.
  select * into r from public.web_book(wa, sa, pg_temp.at(d, '10:00'), null, 'Mrs Goh', '+65 8222 3333', null, 'Marcus', '', 'centre', true);
  if r.provider_id <> t2 then raise exception 'FAIL: anyone with one tutor free'; end if;
  if exists (select 1 from public.web_book(wa, sa, pg_temp.at(d, '10:00'), null, 'Ms Ong', '+65 8444 5555', null, 'Ryan', '', 'centre', true)) then raise exception 'FAIL: anyone with nobody free'; end if;

  -- Privacy: a web booking never attaches to a contact that belongs to a bot chat, even with the same phone.
  bot_contact := public.bot_get_or_create_contact(wa, 'telegram', 'tg1', 'Bot Parent', '+65 9777 6666');
  select * into r from public.web_book(wa, sa, pg_temp.at(d, '11:00'), t2, 'Someone Typing', '97776666', null, 'Kid', '', 'centre', true);
  if r.booking_id is null then raise exception 'FAIL: booking next to a bot contact'; end if;
  if (select parent_contact_id from public.bookings where id = r.booking_id) = bot_contact then raise exception 'FAIL: web booking attached to a bot user'; end if;
  if exists (select 1 from public.bot_my_bookings(wa, bot_contact)) then raise exception 'FAIL: bot user sees a stranger''s web booking'; end if;
end $$;
reset role;

-- Signed-in browser users cannot call any of it.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.web_get_business('bright-minds'); raise exception 'FAIL: signed-in user called web_get_business';
  exception when insufficient_privilege then null; end;
  begin perform * from public.web_book('10000000-0000-0000-0000-00000000000a', '50000000-0000-0000-0000-00000000000a', now(), null, 'x', '91234567', null, 'y', '', 'centre', true);
    raise exception 'FAIL: signed-in user called web_book';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
