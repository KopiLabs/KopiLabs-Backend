-- Availability engine (blueprint p.5): works out bookable times so staff no longer post slots by hand.
-- Both the booking page and the bot call this, so they always show the same free times.
--
-- Start times step by (duration + buffer) from the start of each window.
-- shortcut: fixed step, no book-ahead / cancel-cutoff rules yet; add them when the booking page needs them.

create function public.bookable_times(p_service uuid, p_from date, p_to date, p_provider uuid default null)
returns table(provider_id uuid, start_at timestamptz, end_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare s services; tz text; dur interval;
begin
  select * into s from services where id = p_service and active;
  if s.id is null then return; end if;
  -- Signed-in users must belong to the workspace; the service role (no uid) is the booking page / bot.
  if auth.uid() is not null and not public.is_member(s.workspace_id) then raise exception 'Not allowed'; end if;
  if p_to < p_from or p_to - p_from > 62 then raise exception 'Date range must be 0-62 days'; end if;
  select timezone into tz from workspaces where id = s.workspace_id;
  dur := make_interval(mins => s.duration_min);

  return query
  with days as (
    select g::date as d from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g
  ), provs as (
    select ps.provider_id from provider_services ps join providers p on p.id = ps.provider_id
    where ps.service_id = s.id and p.active and (p_provider is null or p.id = p_provider)
  ), windows as (
    select pr.provider_id, (days.d + r.start_time) at time zone tz as ws, (days.d + r.end_time) at time zone tz as we
    from provs pr cross join days
    join availability_rules r on r.provider_id = pr.provider_id and r.weekday = extract(dow from days.d)::int
    union all
    select pr.provider_id, (e.day + e.start_time) at time zone tz, (e.day + e.end_time) at time zone tz
    from provs pr join availability_exceptions e
      on e.provider_id = pr.provider_id and e.kind = 'extra' and e.day between p_from and p_to
  ), cands as (
    select w.provider_id, g as st
    from windows w,
      lateral generate_series(w.ws, w.we - dur, make_interval(mins => s.duration_min + s.buffer_min)) g
  )
  select distinct c.provider_id, c.st, c.st + dur
  from cands c
  where c.st > now()
    and not exists (                       -- leave / blocked time
      select 1 from availability_exceptions e
      where e.provider_id = c.provider_id and e.kind = 'off'
        and ((e.start_time is null and e.day = (c.st at time zone tz)::date)
          or (e.start_time is not null and
              tstzrange((e.day + e.start_time) at time zone tz, (e.day + e.end_time) at time zone tz)
              && tstzrange(c.st, c.st + dur))))
    and not exists (                       -- clashes with a live booking (group classes may share a start)
      select 1 from bookings b
      where b.provider_id = c.provider_id and b.start_at is not null
        and b.status in ('confirmed','attended','no_show')
        and tstzrange(b.start_at, b.end_at) && tstzrange(c.st, c.st + dur + make_interval(mins => s.buffer_min))
        and not (s.capacity > 1 and b.service_id = s.id and b.start_at = c.st))
    and (s.capacity = 1 or (           -- group class: still has seats
      select count(*) from bookings b
      where b.service_id = s.id and b.provider_id = c.provider_id and b.start_at = c.st
        and b.status in ('confirmed','attended','no_show')) < s.capacity)
  order by 2, 1;
end $$;

revoke execute on function public.bookable_times(uuid, date, date, uuid) from public, anon;
grant execute on function public.bookable_times(uuid, date, date, uuid) to authenticated, service_role;
