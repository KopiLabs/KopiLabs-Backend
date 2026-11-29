-- Fix: free times left no break after a booked lesson. The buffer was only added after the NEW lesson, never after the
-- EXISTING one, so a tutor could get a lesson of a buffered service followed straight away by another service.
-- Now (blueprint p.5 "buffer between bookings"):
--   * a booked lesson occupies its time plus ITS OWN service's buffer, whatever service the new lesson is;
--   * a business can set a default gap: workspaces.settings.buffer_between_bookings_min (whole minutes, default 0);
--   * the break after any lesson is the larger of the service buffer and the business default, and free start times
--     step by (length + that break) so the day stays tidy.
-- A non-numeric, negative or huge setting is ignored (treated as 0). Same signature, so create or replace is safe.

create or replace function public.bookable_times(p_service uuid, p_from date, p_to date, p_provider uuid default null)
returns table(provider_id uuid, start_at timestamptz, end_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare s services; tz text; dur interval; wbuf int; buf int;
begin
  select * into s from services where id = p_service and active;
  if s.id is null then return; end if;
  if auth.uid() is not null and not public.is_member(s.workspace_id) then raise exception 'Not allowed'; end if;
  if p_to < p_from or p_to - p_from > 62 then raise exception 'Date range must be 0-62 days'; end if;
  select w.timezone,
         case when (w.settings->>'buffer_between_bookings_min') ~ '^[0-9]{1,3}$'
              then (w.settings->>'buffer_between_bookings_min')::int else 0 end
    into tz, wbuf from workspaces w where w.id = s.workspace_id;
  dur := make_interval(mins => s.duration_min);
  buf := greatest(s.buffer_min, wbuf);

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
      lateral generate_series(w.ws, w.we - dur, make_interval(mins => s.duration_min + buf)) g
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
    and not exists (                       -- clashes with a live booking plus that booking's own break
      select 1 from bookings b left join services bs on bs.id = b.service_id
      where b.provider_id = c.provider_id and b.start_at is not null
        and b.status in ('confirmed','attended','no_show')
        and tstzrange(b.start_at, b.end_at + make_interval(mins => greatest(coalesce(bs.buffer_min, 0), wbuf)))
            && tstzrange(c.st, c.st + dur + make_interval(mins => buf))
        and not (s.capacity > 1 and b.service_id = s.id and b.start_at = c.st))
    and (s.capacity = 1 or (               -- group class: still has seats
      select count(*) from bookings b
      where b.service_id = s.id and b.provider_id = c.provider_id and b.start_at = c.st
        and b.status in ('confirmed','attended','no_show')) < s.capacity)
  order by 2, 1;
end $$;
