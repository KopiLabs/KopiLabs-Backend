-- Breaks after lessons: a booked lesson's own buffer applies after it (even for a different service), and a business can
-- set a default gap with settings.buffer_between_bookings_min. Rolls back; "PASS" means all held. Times are Asia/Singapore.
begin;
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A');
insert into public.providers(id, workspace_id, name) values ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'P');
insert into public.services(id, workspace_id, name, duration_min, buffer_min) values
  ('50000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'with 30 min buffer', 60, 30),
  ('50000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000a', 'no buffer',         60, 0);
insert into public.provider_services
  select '20000000-0000-0000-0000-000000000001', id from public.services;
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a'::uuid, '20000000-0000-0000-0000-000000000001'::uuid, w, '09:00'::time, '14:00'::time from generate_series(0, 6) w;

create function pg_temp.times(svc uuid, day date) returns text language sql as $$
  select coalesce(string_agg(to_char(start_at at time zone 'Asia/Singapore', 'HH24:MI'), ',' order by start_at), '')
  from public.bookable_times(svc, day, day) $$;
create function pg_temp.book(svc uuid, day date, t time, mins int) returns void language sql as $$
  insert into public.bookings(workspace_id, provider_id, service_id, student_name, start_at, end_at)
  values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', svc, 'x',
          (day + t) at time zone 'Asia/Singapore', (day + t + make_interval(mins => mins)) at time zone 'Asia/Singapore') $$;

do $$
declare sa uuid := '50000000-0000-0000-0000-00000000000a'; sb uuid := '50000000-0000-0000-0000-00000000000b'; d date := current_date + 14; r text;
begin
  -- 1. A lesson of the buffered service at 09:00 keeps the tutor busy until 10:30, so the NEXT lesson (any service)
  --    cannot start at 10:00. Before the fix the unbuffered service was offered 10:00, back-to-back with no break.
  perform pg_temp.book(sa, d, '09:00', 60);
  r := pg_temp.times(sb, d);
  if r <> '11:00,12:00,13:00' then raise exception 'FAIL: no break after a buffered lesson, got %', r; end if;
  r := pg_temp.times(sa, d);
  if r <> '10:30,12:00' then raise exception 'FAIL: buffered service grid, got %', r; end if;

  -- 2. Business-wide gap of 15 minutes: even an unbuffered service gets a 15 minute break, and slots step by 75 minutes.
  update public.workspaces set settings = settings || '{"buffer_between_bookings_min": 15}';
  r := pg_temp.times(sb, d + 1);
  if r <> '09:00,10:15,11:30,12:45' then raise exception 'FAIL: business buffer grid, got %', r; end if;

  -- 3. With a booking at 10:15 only that start disappears; the neighbours stay (they just touch the buffer edge).
  perform pg_temp.book(sb, d + 2, '10:15', 60);
  r := pg_temp.times(sb, d + 2);
  if r <> '09:00,11:30,12:45' then raise exception 'FAIL: neighbours of a booking, got %', r; end if;

  -- 4. A garbage or negative setting is ignored (treated as no business buffer).
  update public.workspaces set settings = settings || jsonb_build_object('buffer_between_bookings_min', 'abc');
  if pg_temp.times(sb, d + 3) <> '09:00,10:00,11:00,12:00,13:00' then raise exception 'FAIL: garbage setting not ignored'; end if;
  update public.workspaces set settings = settings || '{"buffer_between_bookings_min": -5}';
  if pg_temp.times(sb, d + 3) <> '09:00,10:00,11:00,12:00,13:00' then raise exception 'FAIL: negative setting not ignored'; end if;
end $$;

select 'PASS' as result;
rollback;
