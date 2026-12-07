-- Pilot requests: reply role check, used-once codes, consent before booking + record, PDPA contact, ids in My bookings,
-- trial flag, level rule, one trial per child, minimum notice, talk-to-staff thread. Rolls back; "PASS" means all held.
begin;
insert into public.workspaces(id, name, slug, pdpa_contact_name, pdpa_contact_email, privacy_notice_version) values
  ('10000000-0000-0000-0000-00000000000a', 'A', 'biz-a', 'Ms Data', 'data@a.test', '3');
insert into public.workspaces(id, name, slug) values ('10000000-0000-0000-0000-00000000000b', 'B', 'biz-b');
insert into public.providers(id, workspace_id, name) values ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Ms Tan');
insert into public.services(id, workspace_id, name, duration_min, is_trial, eligible_levels) values
  ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Primary trial', 60, true, array['P3','P4']);
insert into public.services(id, workspace_id, name, duration_min) values ('50000000-0000-0000-0000-00000000000c', '10000000-0000-0000-0000-00000000000a', 'Trial class', 60);
insert into public.provider_services values ('20000000-0000-0000-0000-0000000000a1', '50000000-0000-0000-0000-00000000000a');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a'::uuid, '20000000-0000-0000-0000-0000000000a1'::uuid, w, '00:00'::time, '23:00'::time from generate_series(0, 6) w;
insert into public.channels(id, workspace_id, type, external_id) values ('30000000-0000-0000-0000-000000000009', null, 'telegram', '900');
insert into public.chat_links(channel_id, chat_id, workspace_id, role) values
  ('30000000-0000-0000-0000-000000000009', 'boss', '10000000-0000-0000-0000-00000000000a', 'admin'),
  ('30000000-0000-0000-0000-000000000009', 'mum', '10000000-0000-0000-0000-00000000000a', 'parent'),
  ('30000000-0000-0000-0000-000000000009', 'other-boss', '10000000-0000-0000-0000-00000000000b', 'admin');
create function pg_temp.at(day date, t time) returns timestamptz language sql as $$ select (day + t) at time zone 'Asia/Singapore' $$;

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; sa uuid := '50000000-0000-0000-0000-00000000000a'; t1 uuid := '20000000-0000-0000-0000-0000000000a1';
        d date := current_date + 14; p uuid; b uuid; r record; n int; soon int;
begin
  -- starter trial name is flagged automatically
  if not (select is_trial from public.services where id = '50000000-0000-0000-0000-00000000000c') then raise exception 'FAIL: trial flag trigger'; end if;
  select * into r from public.bot_list_services(wa) where id = sa;
  if not r.is_trial or r.eligible_field <> 'level' or r.eligible_values <> array['P3','P4'] then raise exception 'FAIL: service fields'; end if;
  select * into r from public.bot_get_info(wa);
  if r.pdpa_contact_name <> 'Ms Data' or r.pdpa_contact_email <> 'data@a.test' or r.privacy_notice_version <> '3' then raise exception 'FAIL: pdpa contact'; end if;

  -- consent before booking, and what was agreed
  p := public.bot_get_or_create_contact(wa, 'telegram', 'mum', 'Mrs Lee');
  begin perform public.bot_book(wa, p, sa, t1, pg_temp.at(d, '10:00'), 'Ethan', 'P3'); raise exception 'FAIL: booked without consent';
  exception when raise_exception then if sqlerrm <> 'Consent is required' then raise; end if; end;
  perform public.bot_record_consent(wa, p, '3', 'telegram', 'abc123');
  perform public.bot_record_consent(wa, p, '3', 'telegram', 'abc123');
  if (select count(*) from public.consent_records where contact_id = p) <> 1 then raise exception 'FAIL: duplicate consent row'; end if;
  select * into r from public.bot_get_consent(wa, p);
  if r.consent_at is null or r.version <> '3' or r.channel <> 'telegram' or r.text_hash <> 'abc123' then raise exception 'FAIL: consent read'; end if;
  if exists (select 1 from public.bot_get_consent('10000000-0000-0000-0000-00000000000b', p)) then raise exception 'FAIL: consent leaked across businesses'; end if;

  -- level rule, then one trial per child (siblings each get one; a cancelled trial frees it)
  begin perform public.bot_book(wa, p, sa, t1, pg_temp.at(d, '10:00'), 'Ethan', 'Sec 4'); raise exception 'FAIL: wrong level booked';
  exception when raise_exception then if sqlerrm <> 'Not eligible for this level' then raise; end if; end;
  b := public.bot_book(wa, p, sa, t1, pg_temp.at(d, '10:00'), 'Ethan', 'P3');
  if b is null then raise exception 'FAIL: eligible trial refused'; end if;
  select * into r from public.bot_my_bookings(wa, p);
  if r.service_id <> sa or r.provider_id <> t1 or r.student_contact_id is null then raise exception 'FAIL: ids in my bookings'; end if;
  begin perform public.bot_book(wa, p, sa, t1, pg_temp.at(d, '12:00'), 'ethan', 'P3'); raise exception 'FAIL: second trial';
  exception when raise_exception then if sqlerrm <> 'Trial already used' then raise; end if; end;
  if public.bot_book(wa, p, sa, t1, pg_temp.at(d, '12:00'), 'Mia', '') is null then raise exception 'FAIL: sibling / unknown level refused'; end if;
  if public.cancel_service_booking(b, false) <> 'cancelled' then raise exception 'FAIL: setup cancel'; end if;
  if public.bot_book(wa, p, sa, t1, pg_temp.at(d, '14:00'), 'Ethan', 'P3') is null then raise exception 'FAIL: cancelled trial not freed'; end if;

  -- minimum notice
  select count(*) into soon from public.bot_available_times(wa, sa, current_date, current_date + 3) where start_at < now() + interval '24 hours';
  if soon = 0 then raise exception 'FAIL: setup, no near times'; end if;
  update public.workspaces set settings = settings || '{"min_notice_minutes": 1440}' where id = wa;
  select count(*) into n from public.bot_available_times(wa, sa, current_date, current_date + 3) where start_at < now() + interval '24 hours';
  if n <> 0 then raise exception 'FAIL: minimum notice ignored'; end if;
  if (select count(*) from public.bot_available_times(wa, sa, d, d)) = 0 then raise exception 'FAIL: far times hidden'; end if;

  -- staff replies only from this business's admin chat
  begin perform public.bot_reply_to_contact(wa, p, 'hi', 'mum'); raise exception 'FAIL: parent replied as staff';
  exception when raise_exception then if sqlerrm <> 'Not allowed' then raise; end if; end;
  begin perform public.bot_reply_to_contact(wa, p, 'hi', 'other-boss'); raise exception 'FAIL: other business admin replied';
  exception when raise_exception then if sqlerrm <> 'Not allowed' then raise; end if; end;
  begin perform public.bot_reply_to_contact(wa, p, 'hi'); raise exception 'FAIL: anonymous reply';
  exception when raise_exception then if sqlerrm <> 'Not allowed' then raise; end if; end;
  if (select count(*) from public.bot_reply_to_contact(wa, p, 'hi', 'boss')) <> 1 then raise exception 'FAIL: admin reply'; end if;

  -- talk-to-staff thread
  if public.bot_set_thread_data(wa, p, '{"a":1}') then raise exception 'FAIL: data without a thread'; end if;
  if not public.bot_open_thread(wa, p, 'asked') or public.bot_open_thread(wa, p, 'again') then raise exception 'FAIL: open is one-shot'; end if;
  if not public.bot_set_thread_data(wa, p, '{"alert_message_id": 55}') then raise exception 'FAIL: save data'; end if;
  begin perform public.bot_set_thread_data(wa, p, '[1]'); raise exception 'FAIL: non-object data';
  exception when raise_exception then if sqlerrm not like 'Thread data%' then raise; end if; end;
  select * into r from public.bot_get_thread(wa, p);
  if r.status <> 'staff' or r.reason <> 'asked' or r.bot_data->>'alert_message_id' <> '55' then raise exception 'FAIL: read thread'; end if;
  begin perform public.bot_close_thread(wa, p, 'other-boss'); raise exception 'FAIL: outsider closed';
  exception when raise_exception then if sqlerrm <> 'Not allowed' then raise; end if; end;
  if not public.bot_close_thread(wa, p, 'boss') or public.bot_close_thread(wa, p) then raise exception 'FAIL: close is one-shot'; end if;
  if (select closed_by from public.bot_get_thread(wa, p)) <> 'staff:boss' then raise exception 'FAIL: closed_by'; end if;
  if not public.bot_open_thread(wa, p) or not public.bot_close_thread(wa, p) then raise exception 'FAIL: reopen and parent close'; end if;
  begin perform public.bot_open_thread('10000000-0000-0000-0000-00000000000b', p); raise exception 'FAIL: thread across businesses';
  exception when raise_exception then if sqlerrm <> 'Unknown contact' then raise; end if; end;

  -- a used code stays used
  insert into public.staff_invites(workspace_id, code_hash, role, provider_id, expires_at, used_at)
    values (wa, 'x', 'tutor', t1, now() + interval '1 day', now());
  begin update public.staff_invites set used_at = now() + interval '1 second' where code_hash = 'x'; raise exception 'FAIL: invite reused';
  exception when raise_exception then if sqlerrm <> 'This link was already used' then raise; end if; end;
end $$;
reset role;

set local role anon;
do $$ begin
  begin perform public.bot_get_thread('10000000-0000-0000-0000-00000000000a', gen_random_uuid()); raise exception 'FAIL: anon read thread';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
