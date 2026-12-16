-- bot_booking_source: one business's booking source ('bot', 'web', 'crm'), read only; null for another business's
-- booking or an unknown id; changes nothing; browser roles can't call it. Rolls back; "PASS" = all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'PA'),
  ('20000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'PB');
insert into public.bookings(id, workspace_id, provider_id, student_name, start_at, end_at, source) values
  ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000a',
   'k', '2027-01-04 02:00+00', '2027-01-04 03:00+00', 'bot'),
  ('30000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000a',
   'k', '2027-01-04 04:00+00', '2027-01-04 05:00+00', 'web'),
  ('30000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000a',
   'k', '2027-01-04 06:00+00', '2027-01-04 07:00+00', 'crm'),
  ('30000000-0000-0000-0000-000000000004', '10000000-0000-0000-0000-00000000000b', '20000000-0000-0000-0000-00000000000b',
   'k', '2027-01-04 02:00+00', '2027-01-04 03:00+00', 'web');

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        n int; before text;
begin
  -- Each source as saved.
  if public.bot_booking_source(wa, '30000000-0000-0000-0000-000000000001') is distinct from 'bot' then raise exception 'FAIL: bot'; end if;
  if public.bot_booking_source(wa, '30000000-0000-0000-0000-000000000002') is distinct from 'web' then raise exception 'FAIL: web'; end if;
  if public.bot_booking_source(wa, '30000000-0000-0000-0000-000000000003') is distinct from 'crm' then raise exception 'FAIL: crm'; end if;
  if public.bot_booking_source(wb, '30000000-0000-0000-0000-000000000004') is distinct from 'web' then raise exception 'FAIL: B''s own'; end if;

  -- Another business's booking, or an unknown id: null.
  if public.bot_booking_source(wb, '30000000-0000-0000-0000-000000000001') is not null then raise exception 'FAIL: A''s booking read as B'; end if;
  if public.bot_booking_source(wa, '30000000-0000-0000-0000-000000000004') is not null then raise exception 'FAIL: B''s booking read as A'; end if;
  if public.bot_booking_source(wa, '30000000-0000-0000-0000-0000000000ff') is not null then raise exception 'FAIL: unknown id'; end if;
  if public.bot_booking_source(wa, null) is not null then raise exception 'FAIL: null id'; end if;

  -- Read only: nothing changes.
  select count(*), string_agg(id::text || source || status, ',' order by id) into n, before from public.bookings;
  perform public.bot_booking_source(wa, '30000000-0000-0000-0000-000000000001');
  if (select string_agg(id::text || source || status, ',' order by id) from public.bookings) is distinct from before
     or (select count(*) from public.bookings) <> n then raise exception 'FAIL: a read changed bookings'; end if;
end $$;
reset role;

-- Browser roles can't call it.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.bot_booking_source('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-000000000001');
        raise exception 'FAIL: signed-in user called bot_booking_source';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
  begin perform public.bot_booking_source('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-000000000001');
        raise exception 'FAIL: anon called bot_booking_source';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
