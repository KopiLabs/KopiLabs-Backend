-- bookable_times: hours, off days/ranges, extra hours, bookings, buffers, group capacity, access.
-- Rolls back; "PASS" means all held. Times are Asia/Singapore (the default workspace timezone).
begin;
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000d1', 'stranger@test.invalid');
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'P');
insert into public.services(id, workspace_id, name, duration_min, buffer_min, capacity) values
  ('50000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'one-hour',  60,  0, 1),
  ('50000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'buffered',  60, 30, 1),
  ('50000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000a', 'group',     60,  0, 2);
insert into public.provider_services(provider_id, service_id)
  select '20000000-0000-0000-0000-000000000001', id from public.services;

-- Hours: every weekday 09:00-12:00. Use two future days: D (normal) and D2 (the day after).
create temp table t as select (current_date + 14) as d, (current_date + 15) as d2;
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', w, '09:00', '12:00'
  from generate_series(0, 6) w;

create function pg_temp.times(svc uuid, day date) returns text language sql as $$
  select coalesce(string_agg(to_char(start_at at time zone 'Asia/Singapore', 'HH24:MI'), ',' order by start_at), '')
  from public.bookable_times(svc, day, day)
$$;

do $$ declare d date; d2 date; svc1 uuid := '50000000-0000-0000-0000-000000000001'; r text; begin
  select t.d, t.d2 into d, d2 from t;

  r := pg_temp.times(svc1, d);
  if r <> '09:00,10:00,11:00' then raise exception 'FAIL: plain hours, got %', r; end if;

  -- A booking removes its slot.
  insert into public.bookings(workspace_id, provider_id, service_id, student_name, start_at, end_at)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', svc1, 'x',
            (d + time '10:00') at time zone 'Asia/Singapore', (d + time '11:00') at time zone 'Asia/Singapore');
  r := pg_temp.times(svc1, d);
  if r <> '09:00,11:00' then raise exception 'FAIL: booking not removed, got %', r; end if;

  -- A cancelled booking does not block.
  update public.bookings set status = 'cancelled';
  if pg_temp.times(svc1, d) <> '09:00,10:00,11:00' then raise exception 'FAIL: cancelled booking blocks'; end if;

  -- Off range 11:00-12:00 removes 11:00; whole-day off on d2 removes everything.
  insert into public.availability_exceptions(workspace_id, provider_id, day, kind, start_time, end_time) values
    ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', d,  'off', '11:00', '12:00');
  insert into public.availability_exceptions(workspace_id, provider_id, day, kind) values
    ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', d2, 'off');
  r := pg_temp.times(svc1, d);
  if r <> '09:00,10:00' then raise exception 'FAIL: off range, got %', r; end if;
  if pg_temp.times(svc1, d2) <> '' then raise exception 'FAIL: whole-day off'; end if;

  -- Extra hours on d2 (still off all day -> extra added back as its own window is blocked by the off day).
  -- So test extra on a third day with no rules for its weekday: delete rules for that weekday.
  delete from public.availability_rules where weekday = extract(dow from d + 2)::int;
  insert into public.availability_exceptions(workspace_id, provider_id, day, kind, start_time, end_time) values
    ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', d + 2, 'extra', '14:00', '16:00');
  r := pg_temp.times(svc1, d + 2);
  if r <> '14:00,15:00' then raise exception 'FAIL: extra hours, got %', r; end if;

  -- Buffer: 60 min + 30 buffer -> starts every 90 min: 09:00, 10:30.
  r := pg_temp.times('50000000-0000-0000-0000-000000000002', d - 7);
  if r <> '09:00,10:30' then raise exception 'FAIL: buffer, got %', r; end if;

  -- Group class capacity 2: a booking at 09:00 leaves it open, a second closes it.
  insert into public.bookings(workspace_id, provider_id, service_id, student_name, start_at, end_at, exclusive)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000003', 'g1',
            (d - 7 + time '09:00') at time zone 'Asia/Singapore', (d - 7 + time '10:00') at time zone 'Asia/Singapore', false);
  r := pg_temp.times('50000000-0000-0000-0000-000000000003', d - 7);
  if r <> '09:00,10:00,11:00' then raise exception 'FAIL: group open after 1 of 2, got %', r; end if;
  insert into public.bookings(workspace_id, provider_id, service_id, student_name, start_at, end_at, exclusive)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000003', 'g2',
            (d - 7 + time '09:00') at time zone 'Asia/Singapore', (d - 7 + time '10:00') at time zone 'Asia/Singapore', false);
  r := pg_temp.times('50000000-0000-0000-0000-000000000003', d - 7);
  if r <> '10:00,11:00' then raise exception 'FAIL: group full, got %', r; end if;

  -- Past days return nothing.
  if pg_temp.times(svc1, current_date - 3) <> '' then raise exception 'FAIL: past times offered'; end if;
end $$;

-- Access: a signed-in stranger is refused; an over-long range is refused.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d1"}';
do $$ begin
  begin
    perform * from public.bookable_times('50000000-0000-0000-0000-000000000001', current_date, current_date + 1);
    raise exception 'FAIL: stranger allowed';
  exception when raise_exception then
    if sqlerrm not like 'Not allowed%' then raise; end if;
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', true);   -- back to the service role (no signed-in user)
do $$ begin
  begin
    perform * from public.bookable_times('50000000-0000-0000-0000-000000000001', current_date, current_date + 100);
    raise exception 'FAIL: long range allowed';
  exception when raise_exception then
    if sqlerrm not like 'Date range%' then raise; end if;
  end;
end $$;

select 'PASS' as result;
rollback;
