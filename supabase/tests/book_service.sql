-- book_service: books free times, refuses taken / off-grid / inactive, respects access.
-- Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'prov@test.invalid');
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'provider');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'P');
insert into public.services(id, workspace_id, name, duration_min) values
  ('50000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'one-hour', 60);
insert into public.provider_services values ('20000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000001');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', w, '09:00', '12:00'
  from generate_series(0, 6) w;

create function pg_temp.at(day date, t time) returns timestamptz language sql as $$
  select (day + t) at time zone 'Asia/Singapore' $$;

-- Service role (no signed-in user): the bot / booking page path.
do $$ declare d date := current_date + 14; b uuid; r text;
  svc uuid := '50000000-0000-0000-0000-000000000001'; prov uuid := '20000000-0000-0000-0000-000000000001'; begin
  b := public.book_service(svc, prov, pg_temp.at(d, '10:00'), 'kid1');
  if b is null then raise exception 'FAIL: free time was refused'; end if;
  if (select end_at - start_at from public.bookings where id = b) <> interval '60 minutes' then raise exception 'FAIL: end time'; end if;

  if public.book_service(svc, prov, pg_temp.at(d, '10:00'), 'kid2') is not null then raise exception 'FAIL: double-book'; end if;
  if public.book_service(svc, prov, pg_temp.at(d, '10:30'), 'kid2') is not null then raise exception 'FAIL: off-grid time booked'; end if;
  if public.book_service(svc, prov, pg_temp.at(d, '13:00'), 'kid2') is not null then raise exception 'FAIL: outside hours booked'; end if;
  if public.book_service(svc, prov, pg_temp.at(current_date - 1, '10:00'), 'kid2') is not null then raise exception 'FAIL: past booked'; end if;

  -- After cancelling, the time frees up again.
  update public.bookings set status = 'cancelled' where id = b;
  if public.book_service(svc, prov, pg_temp.at(d, '10:00'), 'kid3') is null then raise exception 'FAIL: freed time refused'; end if;

  -- Inactive service is refused.
  update public.services set active = false;
  if public.book_service(svc, prov, pg_temp.at(d, '11:00'), 'kid4') is not null then raise exception 'FAIL: inactive service booked'; end if;
  update public.services set active = true;
end $$;

-- Signed-in: owner can book, provider cannot.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  if public.book_service('50000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001',
       pg_temp.at(current_date + 15, '09:00'), 'kid5') is null then raise exception 'FAIL: owner could not book'; end if;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  begin
    perform public.book_service('50000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001',
       pg_temp.at(current_date + 15, '10:00'), 'kid6');
    raise exception 'FAIL: provider could book';
  exception when raise_exception then
    if sqlerrm not like 'Not allowed%' then raise; end if;
  end;
end $$;
reset role;

select 'PASS' as result;
rollback;
