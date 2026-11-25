-- add_member, workspace_team, cancel_service_booking, reschedule_booking. Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'prov@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a3', 'newbie@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a4', 'otherprov@test.invalid'),
  ('00000000-0000-0000-0000-0000000000d1', 'stranger@test.invalid');
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'provider'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a4', 'provider');
insert into public.providers(id, workspace_id, name, user_id) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'Mine',  '00000000-0000-0000-0000-0000000000a2'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'Other', '00000000-0000-0000-0000-0000000000a4');
insert into public.services(id, workspace_id, name, duration_min) values
  ('50000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'one-hour', 60);
insert into public.provider_services values
  ('20000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000001'),
  ('20000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000001');
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', w, '09:00', '12:00' from generate_series(0, 6) w;

create function pg_temp.at(day date, t time) returns timestamptz language sql as $$
  select (day + t) at time zone 'Asia/Singapore' $$;
create function pg_temp.bk(prov uuid, st timestamptz) returns uuid language sql as $$
  insert into public.bookings(workspace_id, provider_id, service_id, student_name, start_at, end_at, reminded)
  values ('10000000-0000-0000-0000-00000000000a', prov, '50000000-0000-0000-0000-000000000001', 'k', st, st + interval '1 hour', '{24}')
  returning id $$;

-- Customer path (service role, no signed-in user): the 24h cut-off applies.
do $$ declare far uuid; near uuid; r text; d date := current_date + 14; mine uuid := '20000000-0000-0000-0000-000000000001'; begin
  far  := pg_temp.bk(mine, pg_temp.at(d, '10:00'));
  near := pg_temp.bk(mine, now() + interval '5 hours');
  if public.cancel_service_booking(near) <> 'too_late' then raise exception 'FAIL: cancel inside cut-off allowed'; end if;
  if public.reschedule_booking(near, pg_temp.at(d, '09:00')) <> 'too_late' then raise exception 'FAIL: reschedule inside cut-off allowed'; end if;
  if public.cancel_service_booking(near, false) <> 'cancelled' then raise exception 'FAIL: staff-style cancel blocked'; end if;
  if public.cancel_service_booking(near) <> 'not_found' then raise exception 'FAIL: cancelled twice'; end if;
  if public.cancel_service_booking(gen_random_uuid()) <> 'not_found' then raise exception 'FAIL: unknown id'; end if;

  -- Reschedule: to a free time works and clears reminders; to a taken time is refused and changes nothing.
  r := public.reschedule_booking(far, pg_temp.at(d, '11:00'));
  if r <> 'rescheduled' then raise exception 'FAIL: reschedule got %', r; end if;
  if (select start_at from public.bookings where id = far) <> pg_temp.at(d, '11:00') or (select reminded from public.bookings where id = far) <> '{}'
    then raise exception 'FAIL: reschedule did not move / clear reminders'; end if;
  perform pg_temp.bk(mine, pg_temp.at(d, '09:00'));
  r := public.reschedule_booking(far, pg_temp.at(d, '09:00'));
  if r <> 'unavailable' then raise exception 'FAIL: reschedule onto taken time got %', r; end if;
  if (select start_at from public.bookings where id = far) <> pg_temp.at(d, '11:00') or (select status from public.bookings where id = far) <> 'confirmed'
    then raise exception 'FAIL: failed reschedule changed the booking'; end if;
  if public.cancel_service_booking(far) <> 'cancelled' then raise exception 'FAIL: far cancel'; end if;
end $$;

-- Signed-in rules. Fixtures are created first, as the table owner.
do $$ begin
  perform set_config('test.mine',   pg_temp.bk('20000000-0000-0000-0000-000000000001', now() + interval '3 hours')::text, true);
  perform set_config('test.theirs', pg_temp.bk('20000000-0000-0000-0000-000000000002', now() + interval '3 hours')::text, true);
end $$;
set local role authenticated;
-- Provider cancels their own lesson even inside the cut-off, but not another provider's.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  if public.cancel_service_booking(current_setting('test.mine')::uuid) <> 'cancelled' then raise exception 'FAIL: provider own cancel'; end if;
end $$;
do $$ begin
  begin
    perform public.cancel_service_booking(current_setting('test.theirs')::uuid);
    raise exception 'FAIL: provider cancelled someone else''s booking';
  exception when raise_exception then if sqlerrm not like 'Not allowed%' then raise; end if; end;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d1"}';
do $$ begin
  begin
    perform public.cancel_service_booking(current_setting('test.theirs')::uuid);
    raise exception 'FAIL: stranger cancelled';
  exception when raise_exception then if sqlerrm not like 'Not allowed%' then raise; end if; end;
end $$;

-- Team functions.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  if public.add_member('10000000-0000-0000-0000-00000000000a', 'NEWBIE@test.invalid', 'admin') <> 'added' then raise exception 'FAIL: add_member'; end if;
  if (select role from public.members where user_id = '00000000-0000-0000-0000-0000000000a3') <> 'admin' then raise exception 'FAIL: role not admin'; end if;
  if public.add_member('10000000-0000-0000-0000-00000000000a', 'nobody@test.invalid') <> 'not_found' then raise exception 'FAIL: unknown email'; end if;
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000a', 'newbie@test.invalid', 'owner');
    raise exception 'FAIL: owner role granted';
  exception when raise_exception then if sqlerrm not like 'Role must be%' then raise; end if; end;
  if (select count(*) from public.workspace_team('10000000-0000-0000-0000-00000000000a')) <> 4 then raise exception 'FAIL: team list'; end if;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  if (select count(*) from public.workspace_team('10000000-0000-0000-0000-00000000000a')) <> 0 then raise exception 'FAIL: provider sees team'; end if;
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000a', 'newbie@test.invalid', 'provider');
    raise exception 'FAIL: provider added member';
  exception when raise_exception then if sqlerrm not like 'Only the owner%' then raise; end if; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
