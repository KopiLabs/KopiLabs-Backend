-- closed_days: owner/admin close a day -> every active tutor gets a tagged 'off' that the bookable-times engine honours; reopening removes exactly
-- those rows; a tutor's own leave is kept; front desk / staff / other business can't close; past, duplicate and far-future days refused;
-- existing bookings counted not cancelled; everyone on the team can read. Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'front-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'owner-b@test.invalid');
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A'), ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'front_desk'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');
insert into public.providers(id, workspace_id, name, active) values
  ('20000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'P1', true),
  ('20000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000a', 'P2', true),
  ('20000000-0000-0000-0000-00000000000c', '10000000-0000-0000-0000-00000000000a', 'Retired', false),
  ('20000000-0000-0000-0000-00000000000d', '10000000-0000-0000-0000-00000000000b', 'B1', true);
-- P2 already has their own leave on that day
insert into public.availability_exceptions(workspace_id, provider_id, day, kind)
values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000b', current_date + 10, 'off');
insert into public.bookings(workspace_id, provider_id, status, source, mode, start_at, end_at, student_name)
values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000a', 'confirmed', 'crm', 'centre',
        (current_date + 10)::timestamp at time zone 'Asia/Singapore' + interval '10 hours', (current_date + 10)::timestamp at time zone 'Asia/Singapore' + interval '11 hours', 'X');

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a'; n int;
begin
  n := public.close_day(w, current_date + 10, '  Chinese New Year ');
  if n <> 1 then raise exception 'FAIL: should report the 1 booking already that day, got %', n; end if;
  if (select reason from public.closed_days where workspace_id = w and day = current_date + 10) <> 'Chinese New Year' then raise exception 'FAIL: reason not trimmed'; end if;
  if (select count(*) from public.availability_exceptions where workspace_id = w and day = current_date + 10 and kind = 'off') <> 3 then
    raise exception 'FAIL: P1 and P2 get the closed day, P2 keeps their own, the retired tutor gets none';
  end if;
  if (select count(*) from public.availability_exceptions where closed_day_id is not null) <> 2 then raise exception 'FAIL: both active tutors should be tagged'; end if;
  if (select status from public.bookings where workspace_id = w) <> 'confirmed' then raise exception 'FAIL: booking should be left alone'; end if;
  begin perform public.close_day(w, current_date + 10); raise exception 'FAIL: closed twice';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.close_day(w, current_date - 1); raise exception 'FAIL: closed a past day';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.close_day(w, current_date + 800); raise exception 'FAIL: closed too far ahead';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.close_day('10000000-0000-0000-0000-00000000000b', current_date + 5); raise exception 'FAIL: closed another business';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  perform public.close_day(w, current_date);      -- today is allowed
end $$;

-- the booking engine refuses P1 on the closed day (the existing engine, untouched)
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a';
begin
  if not exists (select 1 from public.availability_exceptions e where e.provider_id = '20000000-0000-0000-0000-00000000000a' and e.day = current_date + 10 and e.kind = 'off' and e.start_time is null) then
    raise exception 'FAIL: the full-day off the engine reads is missing';
  end if;
end $$;

-- the bot's "remove my leave" must not open a closed day
reset role;
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a';
begin
  if public.bot_tutor_remove_exceptions(w, '20000000-0000-0000-0000-00000000000b', current_date + 10) <> 1 then raise exception 'FAIL: only their own leave should be removed'; end if;
  if (select count(*) from public.availability_exceptions where provider_id = '20000000-0000-0000-0000-00000000000b' and day = current_date + 10 and closed_day_id is not null) <> 1 then
    raise exception 'FAIL: the closed day was removed by the bot';
  end if;
  insert into public.availability_exceptions(workspace_id, provider_id, day, kind) values (w, '20000000-0000-0000-0000-00000000000b', current_date + 10, 'off');
end $$;
set local role authenticated;

-- front desk can read but not close or reopen
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$
begin
  if (select count(*) from public.closed_days) <> 2 then raise exception 'FAIL: front desk should read both closed days'; end if;
  begin perform public.close_day('10000000-0000-0000-0000-00000000000a', current_date + 20); raise exception 'FAIL: front desk closed a day';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.reopen_day('10000000-0000-0000-0000-00000000000a', current_date + 10); raise exception 'FAIL: front desk reopened a day';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;
-- the other business sees nothing
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$
begin
  if (select count(*) from public.closed_days) <> 0 then raise exception 'FAIL: B saw A''s closed days'; end if;
end $$;

-- reopen removes exactly the tagged rows, keeps P2's own leave
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a';
begin
  perform public.reopen_day(w, current_date + 10);
  if exists (select 1 from public.closed_days where day = current_date + 10) then raise exception 'FAIL: still closed'; end if;
  if (select count(*) from public.availability_exceptions where workspace_id = w and day = current_date + 10) <> 1 then raise exception 'FAIL: only P2''s own leave should remain'; end if;
end $$;
reset role;
-- deleting a tutor, then the business, still cleans everything up
delete from public.providers where id = '20000000-0000-0000-0000-00000000000a';
do $$
begin
  if exists (select 1 from public.availability_exceptions where provider_id = '20000000-0000-0000-0000-00000000000a') then raise exception 'FAIL: orphan rows after deleting a tutor'; end if;
end $$;
delete from public.bookings where workspace_id = '10000000-0000-0000-0000-00000000000a';
delete from public.workspaces where id = '10000000-0000-0000-0000-00000000000a';
do $$
begin
  if exists (select 1 from public.availability_exceptions where workspace_id = '10000000-0000-0000-0000-00000000000a') then raise exception 'FAIL: orphan rows after deleting the business'; end if;
end $$;
select 'PASS' as result;
rollback;
