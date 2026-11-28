-- Reminders (24h/2h, no instant reminders for late bookings, no double sends) and the daily schedule.
-- Rolls back; "PASS" means all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
update public.workspaces set settings = settings || '{"daily_summary_time":"23:00"}' where id = '10000000-0000-0000-0000-00000000000b';
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Tutor One'),
  ('20000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'Tutor Two'),
  ('20000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'B Tutor');
insert into public.services(id, workspace_id, name, duration_min) values
  ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Lesson', 60);
insert into public.contacts(id, workspace_id, kind, name, channel, chat_id) values
  ('60000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mrs Lee', 'telegram', '111'),
  ('60000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'parent', 'No Chat', null, null);
insert into public.channels(id, workspace_id, type, external_id) values ('30000000-0000-0000-0000-000000000009', null, 'telegram', '900');
insert into public.chat_links(channel_id, chat_id, workspace_id, role, is_current, provider_id) values
  ('30000000-0000-0000-0000-000000000009', '111',  '10000000-0000-0000-0000-00000000000a', 'parent', true, null),
  ('30000000-0000-0000-0000-000000000009', 'adm',  '10000000-0000-0000-0000-00000000000a', 'admin',  true, null),
  ('30000000-0000-0000-0000-000000000009', 'tut',  '10000000-0000-0000-0000-00000000000a', 'tutor',  true, '20000000-0000-0000-0000-0000000000a1'),
  ('30000000-0000-0000-0000-000000000009', 'tut2', '10000000-0000-0000-0000-00000000000a', 'tutor',  true, '20000000-0000-0000-0000-0000000000a2');

create function pg_temp.bk(prov uuid, parent uuid, st timestamptz, made timestamptz default now() - interval '3 days', stat text default 'confirmed') returns uuid language sql as $$
  insert into public.bookings(workspace_id, provider_id, service_id, parent_contact_id, student_name, start_at, end_at, status, created_at)
  values ('10000000-0000-0000-0000-00000000000a', prov, '50000000-0000-0000-0000-00000000000a', parent, 'Ethan', st, st + interval '1 hour', stat, made)
  returning id $$;

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; t1 uuid := '20000000-0000-0000-0000-0000000000a1'; t2 uuid := '20000000-0000-0000-0000-0000000000a2';
        p1 uuid := '60000000-0000-0000-0000-000000000001'; p2 uuid := '60000000-0000-0000-0000-000000000002';
        now0 timestamptz := now(); b1 uuid; b2 uuid; b3 uuid; r record; d0 date := current_date + 20; early timestamptz; late timestamptz; n int;
begin
  -- B1: lesson in 23h, parent p1 with tutor t1. 24h reminder is due, 2h is not.
  b1 := pg_temp.bk(t1, p1, now0 + interval '23 hours');
  perform pg_temp.bk(t1, p1, now0 + interval '10 days');                                   -- far away: never due
  perform pg_temp.bk(t2, p1, now0 + interval '20 hours', now() - interval '3 days', 'cancelled');   -- cancelled
  perform pg_temp.bk(t2, p1, now0 - interval '2 hours');                                   -- already started
  perform pg_temp.bk(t2, p2, now0 + interval '22 hours');                                  -- parent has no chat; tutor t2 does
  if (select array_agg(audience || ':' || chat_id order by audience, chat_id) from public.bot_due_reminders(now0) where booking_id = b1)
      <> array['parent:111','provider:tut'] then raise exception 'FAIL: 24h targets'; end if;
  if (select min(hours) from public.bot_due_reminders(now0) where booking_id = b1) <> 24 then raise exception 'FAIL: hours'; end if;
  if exists (select 1 from public.bot_due_reminders(now0) where start_at > now0 + interval '1 day') then raise exception 'FAIL: far lesson reminded'; end if;
  if exists (select 1 from public.bot_due_reminders(now0) where start_at < now0) then raise exception 'FAIL: past lesson reminded'; end if;
  if (select count(*) from public.bot_due_reminders(now0) where audience = 'provider' and chat_id = 'tut2') <> 1 then raise exception 'FAIL: no-chat parent should not block the tutor'; end if;
  if (select count(*) from public.bot_due_reminders(now0) where audience = 'parent' and booking_id <> b1) <> 0 then raise exception 'FAIL: parent with no chat was targeted'; end if;
  if (select service_name || '|' || provider_name || '|' || student_name from public.bot_due_reminders(now0) where booking_id = b1 and audience = 'parent') <> 'Lesson|Tutor One|Ethan'
    then raise exception 'FAIL: reminder details'; end if;

  perform public.bot_mark_reminded(b1, 24);
  if (select reminded from public.bookings where id = b1) <> '{24}' then raise exception 'FAIL: mark 24'; end if;
  if exists (select 1 from public.bot_due_reminders(now0) where booking_id = b1) then raise exception 'FAIL: reminded twice'; end if;

  -- One hour before the lesson the 2h reminder is due.
  if (select min(hours) from public.bot_due_reminders((select start_at - interval '1 hour' from public.bookings where id = b1)) where booking_id = b1) <> 2
    then raise exception 'FAIL: 2h reminder'; end if;
  perform public.bot_mark_reminded(b1, 2);
  if (select reminded from public.bookings where id = b1) <> '{2,24}' then raise exception 'FAIL: mark 2'; end if;

  -- A lesson booked only 5h ahead gets no 24h reminder at all, and one 2h reminder.
  b2 := pg_temp.bk(t1, p1, now0 + interval '5 hours', now0);
  if exists (select 1 from public.bot_due_reminders(now0) where booking_id = b2) then raise exception 'FAIL: instant reminder for a late booking'; end if;
  if (select min(hours) from public.bot_due_reminders(now0 + interval '3 hours 30 minutes') where booking_id = b2) <> 2 then raise exception 'FAIL: late booking 2h'; end if;

  -- Nothing was ever sent and the lesson is 1h away: only the 2h reminder, and marking it also covers 24h.
  b3 := pg_temp.bk(t1, p1, now0 + interval '30 days');
  if (select min(hours) from public.bot_due_reminders(now0 + interval '30 days' - interval '1 hour') where booking_id = b3) <> 2 then raise exception 'FAIL: smallest hour'; end if;
  if (select count(distinct hours) from public.bot_due_reminders(now0 + interval '30 days' - interval '1 hour') where booking_id = b3) <> 1 then raise exception 'FAIL: two reminders at once'; end if;
  perform public.bot_mark_reminded(b3, 2);
  if (select reminded from public.bookings where id = b3) <> '{2,24}' then raise exception 'FAIL: larger hours not covered'; end if;

  -- Daily schedule: due after the workspace's local time, once per day, per audience.
  early := (d0 + time '07:00') at time zone 'Asia/Singapore';
  late  := (d0 + time '08:30') at time zone 'Asia/Singapore';
  perform pg_temp.bk(t1, p1, (d0 + time '14:00') at time zone 'Asia/Singapore');
  perform pg_temp.bk(t1, p1, (d0 + time '10:00') at time zone 'Asia/Singapore');
  insert into public.leads(workspace_id, parent_name, stage, source) values (wa, 'L1', 'new', 'manual'), (wa, 'L2', 'new', 'manual'), (wa, 'L3', 'lost', 'manual');
  if exists (select 1 from public.bot_due_daily_summaries(early) where workspace_id = wa) then raise exception 'FAIL: summary before the set time'; end if;
  if exists (select 1 from public.bot_due_daily_summaries(late) where workspace_id = '10000000-0000-0000-0000-00000000000b') then raise exception 'FAIL: other business summary time ignored'; end if;
  select * into r from public.bot_due_daily_summaries(late) where workspace_id = wa and audience = 'admin';
  if r.chat_id <> 'adm' or r.day <> d0 or jsonb_array_length(r.lessons) <> 2 or r.new_leads <> 2 then raise exception 'FAIL: admin summary'; end if;
  if (r.lessons->0->>'student') <> 'Ethan' or (r.lessons->0->>'start_at')::timestamptz > (r.lessons->1->>'start_at')::timestamptz then raise exception 'FAIL: lessons order'; end if;
  select * into r from public.bot_due_daily_summaries(late) where workspace_id = wa and audience = 'provider';
  if r.chat_id <> 'tut' or jsonb_array_length(r.lessons) <> 2 then raise exception 'FAIL: tutor summary'; end if;
  if exists (select 1 from public.bot_due_daily_summaries(late) where chat_id = 'tut2') then raise exception 'FAIL: tutor with no lessons got a summary'; end if;
  perform public.bot_mark_summary_sent(wa, d0);
  if exists (select 1 from public.bot_due_daily_summaries(late) where workspace_id = wa) then raise exception 'FAIL: summary sent twice'; end if;
  if not exists (select 1 from public.bot_due_daily_summaries(late + interval '1 day') where workspace_id = wa and audience = 'admin') then raise exception 'FAIL: next day not due'; end if;
  if (select jsonb_array_length(lessons) from public.bot_due_daily_summaries(late + interval '1 day') where workspace_id = wa and audience = 'admin') <> 0
    then raise exception 'FAIL: empty day should still go to admin'; end if;
end $$;
reset role;

-- Signed-in browser users cannot call these.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.bot_due_reminders(); raise exception 'FAIL: signed-in user read reminders';
  exception when insufficient_privilege then null; end;
  begin perform public.bot_due_daily_summaries(); raise exception 'FAIL: signed-in user read summaries';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
