-- Staff side of the bot: info/FAQ, alert outbox (who hears what), messages, tutor linking and hours.
-- Rolls back; "PASS" means all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Tutor One'),
  ('20000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'Tutor Two'),
  ('20000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'Other Biz Tutor');
insert into public.services(id, workspace_id, name, duration_min) values
  ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Lesson', 60);
insert into public.provider_services values
  ('20000000-0000-0000-0000-0000000000a1', '50000000-0000-0000-0000-00000000000a'),
  ('20000000-0000-0000-0000-0000000000a2', '50000000-0000-0000-0000-00000000000a');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a'::uuid, '20000000-0000-0000-0000-0000000000a1'::uuid, w, '09:00'::time, '12:00'::time from generate_series(0, 6) w;
insert into public.faq(workspace_id, title, keywords, answer, sort) values
  ('10000000-0000-0000-0000-00000000000a', 'Fees', '{fee}', 'Primary $280', 2),
  ('10000000-0000-0000-0000-00000000000a', 'Location', '{where}', 'Tampines', 1),
  ('10000000-0000-0000-0000-00000000000b', 'Other', '{x}', 'not for A', 1);
insert into public.channels(id, workspace_id, type, external_id) values ('30000000-0000-0000-0000-000000000009', null, 'telegram', '900');
insert into public.chat_links(channel_id, chat_id, workspace_id, role, is_current, provider_id) values
  ('30000000-0000-0000-0000-000000000009', '111', '10000000-0000-0000-0000-00000000000a', 'parent', true, null),
  ('30000000-0000-0000-0000-000000000009', 'adm', '10000000-0000-0000-0000-00000000000a', 'admin',  true, null),
  ('30000000-0000-0000-0000-000000000009', 'tut', '10000000-0000-0000-0000-00000000000a', 'tutor',  true, '20000000-0000-0000-0000-0000000000a1'),
  ('30000000-0000-0000-0000-000000000009', 'tut2','10000000-0000-0000-0000-00000000000a', 'tutor',  true, '20000000-0000-0000-0000-0000000000a2');
create function pg_temp.at(day date, t time) returns timestamptz language sql as $$ select (day + t) at time zone 'Asia/Singapore' $$;

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        sa uuid := '50000000-0000-0000-0000-00000000000a';
        t1 uuid := '20000000-0000-0000-0000-0000000000a1'; t2 uuid := '20000000-0000-0000-0000-0000000000a2'; tb uuid := '20000000-0000-0000-0000-0000000000b1';
        ch uuid := '30000000-0000-0000-0000-000000000009';
        d date := current_date + 14; dm date;
        p1 uuid; p2 uuid; bk uuid; bk2 uuid; r text; ids uuid[]; n int; m uuid;
begin
  p1 := public.bot_get_or_create_contact(wa, 'telegram', '111', 'Mrs Lee', '+65 9123 4567');
  p2 := public.bot_get_or_create_contact(wa, 'telegram', '222', 'Mr Rahman');
  perform public.bot_record_consent(wa, p1);
  perform public.bot_record_consent(wa, p2);

  -- Info and FAQ: this business only, in order.
  if (select name from public.bot_get_info(wa)) <> 'A' then raise exception 'FAIL: info'; end if;
  if (select array_agg(title order by title) from public.bot_get_faq(wa)) <> array['Fees','Location']
     or (select title from public.bot_get_faq(wa) limit 1) <> 'Location' then raise exception 'FAIL: faq scope/order'; end if;

  -- A parent books: admin and tutor are told (not the parent); only the tutor's own chat, not Tutor Two's.
  delete from public.notifications;
  bk := public.bot_book(wa, p1, sa, t1, pg_temp.at(d, '10:00'), 'Ethan');
  if (select count(*) from public.notifications where kind = 'booking_created' and audience = 'admin') <> 1
     or (select count(*) from public.notifications where kind = 'booking_created' and audience = 'provider') <> 1
     or (select count(*) from public.notifications where audience = 'parent') <> 0 then raise exception 'FAIL: booking alerts'; end if;
  if (select array_agg(chat_id order by chat_id) from public.bot_pending_notifications()) <> array['adm','tut'] then raise exception 'FAIL: booking targets'; end if;
  if (select (payload->>'student') || '|' || (payload->>'parent_name') || '|' || (payload->>'provider') from public.notifications where audience = 'admin') <> 'Ethan|Mrs Lee|Tutor One'
    then raise exception 'FAIL: alert payload'; end if;
  select array_agg(distinct notification_id) into ids from public.bot_pending_notifications();
  if public.bot_mark_delivered(ids) <> 2 then raise exception 'FAIL: mark delivered count'; end if;
  if exists (select 1 from public.bot_pending_notifications()) then raise exception 'FAIL: delivered alerts came back'; end if;

  -- Parent reschedules: ONE "rescheduled" alert (no spurious cancel). Onto a taken time: nothing at all.
  delete from public.notifications;
  r := public.bot_reschedule(wa, p1, bk, pg_temp.at(d, '11:00'));
  if r <> 'rescheduled' then raise exception 'FAIL: reschedule got %', r; end if;
  if (select count(*) from public.notifications where kind = 'booking_cancelled') <> 0 then raise exception 'FAIL: reschedule looked like a cancel'; end if;
  if (select count(*) from public.notifications where kind = 'booking_rescheduled' and audience in ('admin','provider')) <> 2
     or (select count(*) from public.notifications where audience = 'parent') <> 0 then raise exception 'FAIL: reschedule alerts'; end if;
  if (select payload->>'old_start' from public.notifications where audience = 'admin') is null then raise exception 'FAIL: old_start missing'; end if;
  delete from public.notifications;
  bk2 := public.bot_book(wa, p2, sa, t1, pg_temp.at(d, '09:00'), 'Aisyah');
  delete from public.notifications;
  if public.bot_reschedule(wa, p1, bk, pg_temp.at(d, '09:00')) <> 'unavailable' then raise exception 'FAIL: moved onto taken time'; end if;
  if (select count(*) from public.notifications) <> 0 then raise exception 'FAIL: failed reschedule sent alerts'; end if;
  if (select status from public.bookings where id = bk) <> 'confirmed' then raise exception 'FAIL: failed reschedule changed status'; end if;

  -- Parent cancels: admin + tutor hear, parent does not.
  delete from public.notifications;
  if public.bot_cancel(wa, p1, bk) <> 'cancelled' then raise exception 'FAIL: parent cancel'; end if;
  if (select array_agg(audience order by audience) from public.notifications where kind = 'booking_cancelled') <> array['admin','provider']
    then raise exception 'FAIL: parent-cancel audiences'; end if;

  -- Tutor cancels their own lesson: parent + admin hear, the tutor does not; other tutor cannot.
  bk := public.bot_book(wa, p1, sa, t1, pg_temp.at(d, '10:00'), 'Ethan');
  delete from public.notifications;
  if public.bot_tutor_cancel(wa, t2, bk) <> 'not_found' then raise exception 'FAIL: other tutor cancelled it'; end if;
  if public.bot_tutor_cancel(wa, t1, bk) <> 'cancelled' then raise exception 'FAIL: tutor cancel'; end if;
  if (select array_agg(chat_id order by chat_id) from public.bot_pending_notifications() where kind = 'booking_cancelled') <> array['111','adm']
    then raise exception 'FAIL: tutor-cancel targets'; end if;
  if (select count(*) from public.bookings where id = bk and changed_by = 'provider' and status = 'cancelled') <> 1 then raise exception 'FAIL: changed_by'; end if;

  -- Trial lead and "Talk to staff".
  delete from public.notifications;
  perform public.bot_create_lead(wa, p1, 'Mrs Lee', 'Chloe', '+65 9123 4567', 'P4-P6', 'math', 'Saturday');
  if (select count(*) from public.notifications where kind = 'lead_created' and audience = 'admin') <> 1 then raise exception 'FAIL: lead alert'; end if;
  delete from public.notifications;
  m := public.bot_send_staff_message(wa, p1, '  Can I change my slot?  ');
  if (select body from public.messages where id = m) <> 'Can I change my slot?' then raise exception 'FAIL: message not trimmed/stored'; end if;
  if (select payload->>'body' from public.notifications where kind = 'message_from_parent') <> 'Can I change my slot?' then raise exception 'FAIL: message alert'; end if;
  begin perform public.bot_send_staff_message(wa, p1, '   '); raise exception 'FAIL: blank message accepted';
  exception when raise_exception then if sqlerrm not like 'Message must be%' then raise; end if; end;
  begin perform public.bot_send_staff_message(wb, p1, 'hi'); raise exception 'FAIL: foreign contact messaged';
  exception when raise_exception then if sqlerrm not like 'Unknown contact%' then raise; end if; end;
  if (select array_agg(chat_id) from public.bot_reply_to_contact(wa, p1, 'Sure, Thursday works', 'adm')) <> array['111'] then raise exception 'FAIL: reply target'; end if;
  if (select count(*) from public.messages where direction = 'out' and sent_by_chat = 'adm') <> 1 then raise exception 'FAIL: reply not logged'; end if;

  -- Tutor linking.
  if public.bot_link_provider(ch, '111', wa, t1) then raise exception 'FAIL: parent chat linked as tutor'; end if;
  if public.bot_link_provider(ch, 'tut', wa, tb) then raise exception 'FAIL: linked a provider from another business'; end if;
  if not public.bot_link_provider(ch, 'tut', wa, t2) then raise exception 'FAIL: relink refused'; end if;
  if (select provider_name from public.bot_my_provider(ch, 'tut', wa)) <> 'Tutor Two' then raise exception 'FAIL: my provider'; end if;
  perform public.bot_link_provider(ch, 'tut', wa, t1);
  if (select count(*) from public.bot_list_all_providers(wa)) <> 2 then raise exception 'FAIL: provider list'; end if;

  -- Tutor hours: replace weekly hours, bad rule keeps the old ones, leave, extra weekly hours.
  dm := (d + 7) + ((1 - extract(dow from d + 7)::int + 7) % 7);   -- a Monday at least a week after the earlier bookings
  if public.bot_tutor_set_weekly_hours(wa, t1, '[{"weekday":1,"start":"09:00","end":"12:00"}]') <> 1 then raise exception 'FAIL: set hours'; end if;
  begin perform public.bot_tutor_set_weekly_hours(wa, t1, '[{"weekday":2,"start":"15:00","end":"14:00"}]'); raise exception 'FAIL: bad hours accepted';
  exception when check_violation then null; end;
  if (select count(*) from public.bot_tutor_hours(wa, t1) where kind = 'weekly') <> 1 then raise exception 'FAIL: bad hours replaced the old ones'; end if;
  begin perform public.bot_tutor_set_weekly_hours(wb, t1, '[]'); raise exception 'FAIL: foreign workspace edited hours';
  exception when raise_exception then if sqlerrm not like 'Unknown provider%' then raise; end if; end;
  if (select count(*) from public.bot_available_times(wa, sa, dm, dm, t1)) <> 3 then raise exception 'FAIL: hours not used by engine'; end if;
  if (select count(*) from public.bot_available_times(wa, sa, dm + 1, dm + 1, t1)) <> 0 then raise exception 'FAIL: hours replaced but old day still open'; end if;
  perform public.bot_tutor_add_off(wa, t1, dm);
  if (select count(*) from public.bot_available_times(wa, sa, dm, dm, t1)) <> 0 then raise exception 'FAIL: day off ignored'; end if;
  if public.bot_tutor_remove_exceptions(wa, t1, dm) <> 1 then raise exception 'FAIL: remove exception'; end if;
  if (select count(*) from public.bot_available_times(wa, sa, dm, dm, t1)) <> 3 then raise exception 'FAIL: day off not undone'; end if;
  begin perform public.bot_tutor_add_off(wa, t1, dm, '10:00', null); raise exception 'FAIL: half a range accepted';
  exception when raise_exception then if sqlerrm not like 'Give both%' then raise; end if; end;
  if public.bot_tutor_add_extra(wa, t1, dm + 1, '14:00', '16:00', 3) <> 3 then raise exception 'FAIL: extra weeks'; end if;
  if (select count(*) from public.bot_tutor_hours(wa, t1) where kind = 'extra') <> 3 then raise exception 'FAIL: extra rows'; end if;
  if (select count(*) from public.bot_available_times(wa, sa, dm + 8, dm + 8, t1)) <> 2 then raise exception 'FAIL: extra hours not weekly'; end if;
  begin perform public.bot_tutor_add_extra(wa, t1, dm + 1, '14:00', '16:00', 9); raise exception 'FAIL: 9 weeks accepted';
  exception when raise_exception then if sqlerrm not like 'Weeks must be%' then raise; end if; end;
  begin perform public.bot_tutor_add_extra(wa, t1, dm + 1, '16:00', '14:00'); raise exception 'FAIL: backwards extra accepted';
  exception when raise_exception then if sqlerrm not like 'End must be%' then raise; end if; end;

  -- A tutor's week: own lessons only, inside the range.
  bk := public.bot_book(wa, p1, sa, t1, pg_temp.at(dm, '10:00'), 'Ethan');
  if (select count(*) from public.bot_tutor_week(wa, t1, dm, 7)) <> 1 or (select student_name from public.bot_tutor_week(wa, t1, dm, 7)) <> 'Ethan'
    then raise exception 'FAIL: tutor week'; end if;
  if (select count(*) from public.bot_tutor_week(wa, t2, dm, 7)) <> 0 then raise exception 'FAIL: other tutor sees it'; end if;
  if (select count(*) from public.bot_tutor_week(wa, t1, dm + 1, 7)) <> 0 then raise exception 'FAIL: range ignored'; end if;
end $$;
reset role;

-- Signed-in browser users cannot read the outbox or call bot functions.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
insert into public.members(workspace_id, user_id, role) values ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform * from public.notifications; raise exception 'FAIL: owner read the outbox';
  exception when insufficient_privilege then null; end;
  begin perform public.bot_pending_notifications(); raise exception 'FAIL: signed-in user polled alerts';
  exception when insufficient_privilege then null; end;
  if (select count(*) from public.messages) <> 2 then raise exception 'FAIL: owner should see the message log'; end if;
end $$;
reset role;

select 'PASS' as result;
rollback;
