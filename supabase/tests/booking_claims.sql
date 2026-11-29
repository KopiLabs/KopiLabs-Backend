-- "Get reminders on Telegram" claim links: hash-only, single use, expiry, lockout, moves one booking only, no duplicates,
-- cancelled/foreign refused. Rolls back; "PASS" means all held. Times are Asia/Singapore.
begin;
insert into public.workspaces(id, name, slug) values
  ('10000000-0000-0000-0000-00000000000a', 'A', 'biz-a'),
  ('10000000-0000-0000-0000-00000000000b', 'B', 'biz-b');
insert into public.providers(id, workspace_id, name) values ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Ms Tan');
insert into public.services(id, workspace_id, name, duration_min) values ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Maths', 60);
insert into public.provider_services values ('20000000-0000-0000-0000-0000000000a1', '50000000-0000-0000-0000-00000000000a');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a'::uuid, '20000000-0000-0000-0000-0000000000a1'::uuid, w, '09:00'::time, '12:00'::time from generate_series(0, 6) w;
insert into public.channels(id, workspace_id, type, external_id) values
  ('30000000-0000-0000-0000-000000000009', null, 'telegram', '900'),
  ('30000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'telegram', '777');
create function pg_temp.at(day date, t time) returns timestamptz language sql as $$ select (day + t) at time zone 'Asia/Singapore' $$;

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; sa uuid := '50000000-0000-0000-0000-00000000000a'; t1 uuid := '20000000-0000-0000-0000-0000000000a1';
        ch uuid := '30000000-0000-0000-0000-000000000009'; chb uuid := '30000000-0000-0000-0000-00000000000b';
        d date := current_date + 14; r record; c1 text; c2 text; c3 text; c4 text; c5 text; c6 text; web_parent uuid; tg uuid; b1 uuid; b2 uuid; b3 uuid; b5 uuid;
begin
  select * into r from public.web_book(wa, sa, pg_temp.at(d, '09:00'), t1, 'Mrs Lee', '+65 9123 4567', null, 'Ethan Lee', 'Sec 1', 'centre', true); c1 := r.claim_code; b1 := r.booking_id;
  select * into r from public.web_book(wa, sa, pg_temp.at(d, '10:00'), t1, 'Mrs Lee', '91234567', null, 'Mia Lee', '', 'centre', true);          c2 := r.claim_code; b2 := r.booking_id;
  select * into r from public.web_book(wa, sa, pg_temp.at(d, '11:00'), t1, 'Mrs Lee', '9123 4567', null, 'ethan lee', '', 'centre', true);      c3 := r.claim_code; b3 := r.booking_id;
  select id into web_parent from public.contacts where workspace_id = wa and kind = 'parent' and channel = 'web';

  -- Code shape and storage: 20 upper-case characters, only the hash is stored, valid for at most 24 hours.
  if length(c1) <> 20 or c1 <> upper(c1) or c1 = c2 then raise exception 'FAIL: code shape'; end if;
  if exists (select 1 from public.booking_claims where code_hash in (c1, lower(c1), c2, c3)) then raise exception 'FAIL: plain code stored'; end if;
  if (select count(*) from public.booking_claims where expires_at > now() and expires_at <= now() + interval '24 hours 1 minute') <> 3 then raise exception 'FAIL: expiry window'; end if;

  -- Wrong, empty and lookalike codes do nothing; five wrong tries lock the chat, even for a valid code.
  if exists (select 1 from public.bot_claim_booking(ch, 'tg1', 'NOTACODE')) or exists (select 1 from public.bot_claim_booking(ch, 'tg1', '')) then raise exception 'FAIL: bad code accepted'; end if;
  for i in 1..5 loop perform 1 from public.bot_claim_booking(ch, 'guesser', 'WRONG' || i); end loop;
  begin perform public.bot_claim_booking(ch, 'guesser', c1); raise exception 'FAIL: lockout missing';
  exception when raise_exception then if sqlerrm not like 'Too many attempts%' then raise; end if; end;

  -- A real claim (spaces and case do not matter): that one booking moves to the chat; the web contact keeps the others.
  select * into r from public.bot_claim_booking(ch, 'tg1', ' ' || lower(c1) || ' ');
  if r.workspace_id <> wa or r.student_first_name <> 'Ethan' or r.service_name <> 'Maths' or r.provider_name <> 'Ms Tan' or r.workspace_name <> 'A' then raise exception 'FAIL: claim result'; end if;
  tg := r.contact_id;
  if (select channel || chat_id from public.contacts where id = tg) <> 'telegramtg1' or tg = web_parent then raise exception 'FAIL: chat contact'; end if;
  if (select parent_contact_id from public.bookings where id = b1) <> tg then raise exception 'FAIL: booking not moved'; end if;
  if (select parent_contact_id from public.bookings where id = b2) <> web_parent then raise exception 'FAIL: other web booking moved too'; end if;
  if (select name || '|' || phone from public.contacts where id = tg) <> 'Parent|' then raise exception 'FAIL: web contact details copied to the chat contact'; end if;
  if (select count(*) from public.bot_my_bookings(wa, tg)) <> 1 then raise exception 'FAIL: my bookings after claim'; end if;
  if (select array_agg(chat_id) from public._contact_targets(wa, tg)) <> array['tg1'] then raise exception 'FAIL: reminders cannot reach the chat'; end if;
  if (select workspace_id from public.route_chat('telegram', '900', 'tg1')) <> wa then raise exception 'FAIL: chat not routed to the business'; end if;
  if (select count(*) from public.contacts where kind = 'student' and parent_id = tg and name = 'Ethan Lee') <> 1 then raise exception 'FAIL: student contact'; end if;

  -- Single use: a second chat with the same code gets nothing and the booking stays put.
  if exists (select 1 from public.bot_claim_booking(ch, 'tg2', c1)) then raise exception 'FAIL: code used twice'; end if;
  if (select parent_contact_id from public.bookings where id = b1) <> tg then raise exception 'FAIL: booking stolen by a second chat'; end if;

  -- Claiming more of the same family from the same chat reuses the child (no duplicate), and does not merge the web contact.
  if not exists (select 1 from public.bot_claim_booking(ch, 'tg1', c3)) then raise exception 'FAIL: second claim'; end if;
  if (select count(*) from public.contacts where kind = 'student' and parent_id = tg and lower(name) = 'ethan lee') <> 1 then raise exception 'FAIL: duplicate child after second claim'; end if;
  if (select count(*) from public.bot_my_bookings(wa, tg)) <> 2 then raise exception 'FAIL: two claimed bookings'; end if;
  if not exists (select 1 from public.contacts where id = web_parent) or (select parent_contact_id from public.bookings where id = b2) <> web_parent then raise exception 'FAIL: web contact merged away'; end if;

  -- Expired, cancelled, and foreign-business claims are refused.
  select * into r from public.web_book(wa, sa, pg_temp.at(d + 1, '09:00'), t1, 'Mrs Lee', '91234567', null, 'Mia Lee', '', 'centre', true); c4 := r.claim_code;
  update public.booking_claims set expires_at = now() - interval '1 minute' where booking_id = r.booking_id;
  if exists (select 1 from public.bot_claim_booking(ch, 'tg1', c4)) then raise exception 'FAIL: expired code worked'; end if;
  select * into r from public.web_book(wa, sa, pg_temp.at(d + 1, '10:00'), t1, 'Mrs Lee', '91234567', null, 'Mia Lee', '', 'centre', true); c5 := r.claim_code; b5 := r.booking_id;
  if public.cancel_service_booking(b5, false) <> 'cancelled' then raise exception 'FAIL: setup cancel'; end if;
  if exists (select 1 from public.bot_claim_booking(ch, 'tg1', c5)) then raise exception 'FAIL: claim of a cancelled booking worked'; end if;
  select * into r from public.web_book(wa, sa, pg_temp.at(d + 1, '11:00'), t1, 'Mrs Lee', '91234567', null, 'Mia Lee', '', 'centre', true); c6 := r.claim_code;
  if exists (select 1 from public.bot_claim_booking(chb, 'btg1', c6)) then raise exception 'FAIL: business B bot claimed business A booking'; end if;
  if not exists (select 1 from public.bot_claim_booking(ch, 'tg1', c6)) then raise exception 'FAIL: valid claim after a refused attempt'; end if;
end $$;
reset role;

-- Signed-in browser users cannot claim.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform * from public.bot_claim_booking('30000000-0000-0000-0000-000000000009', 'x', 'y'); raise exception 'FAIL: signed-in user claimed';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
