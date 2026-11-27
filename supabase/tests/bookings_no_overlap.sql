-- The database refuses overlapping live bookings for one provider, even on direct inserts.
-- Rolls back; "PASS" means all held.
begin;
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'P1'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'P2');

create function pg_temp.bk(prov uuid, st timestamptz, mins int, stat text default 'confirmed', excl boolean default true) returns void language sql as $$
  insert into public.bookings(workspace_id, provider_id, student_name, start_at, end_at, status, exclusive)
  values ('10000000-0000-0000-0000-00000000000a', prov, 'k', st, st + make_interval(mins => mins), stat, excl) $$;

do $$ declare t timestamptz := date_trunc('hour', now()) + interval '10 days'; p1 uuid := '20000000-0000-0000-0000-000000000001'; p2 uuid := '20000000-0000-0000-0000-000000000002'; begin
  perform pg_temp.bk(p1, t, 60);

  -- Partial overlap and exact overlap on the same provider are refused.
  begin perform pg_temp.bk(p1, t + interval '30 minutes', 60); raise exception 'FAIL: partial overlap allowed';
  exception when exclusion_violation then null; end;
  begin perform pg_temp.bk(p1, t, 60); raise exception 'FAIL: exact overlap allowed';
  exception when exclusion_violation then null; end;

  -- Back-to-back is fine (half-open ranges), another provider is fine.
  perform pg_temp.bk(p1, t + interval '60 minutes', 60);
  perform pg_temp.bk(p2, t, 60);

  -- Cancelled and late-cancelled bookings do not block; group seats (exclusive = false) may share a start.
  perform pg_temp.bk(p1, t + interval '2 hours', 60, 'cancelled');
  perform pg_temp.bk(p1, t + interval '2 hours', 60, 'late_cancelled');
  perform pg_temp.bk(p1, t + interval '2 hours', 60);
  perform pg_temp.bk(p1, t + interval '5 hours', 60, 'confirmed', false);
  perform pg_temp.bk(p1, t + interval '5 hours', 60, 'confirmed', false);

  -- book_service-style path returns null instead of raising when it loses a race (constraint fires inside).
  -- Covered by book_service.sql; here we only prove the constraint exists and is named.
  if not exists (select 1 from pg_constraint where conname = 'bookings_no_overlap') then raise exception 'FAIL: constraint missing'; end if;
end $$;

select 'PASS' as result;
rollback;
