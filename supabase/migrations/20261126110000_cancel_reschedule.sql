-- Cancel / reschedule for bookings made through the availability engine (blueprint p.5).
-- Cut-off: workspaces.settings.cancel_cutoff_hours (default 24) applies to customers only,
-- i.e. the service-role path (bot, booking page) when p_enforce_cutoff is true.
-- Signed-in owner/admin and the booking's own provider are never blocked by the cut-off.
-- Both return text so the bot can answer: cancelled | rescheduled | too_late | unavailable | not_found | legacy.
-- 'legacy' = an old slot-based booking; use cancel_booking for those until the bot moves over.

create function public.cancel_service_booking(p_booking uuid, p_enforce_cutoff boolean default true)
returns text language plpgsql security definer set search_path = public as $$
declare b bookings; cutoff int;
begin
  select * into b from bookings where id = p_booking and status = 'confirmed';
  if b.id is null then return 'not_found'; end if;
  if b.start_at is null then return 'legacy'; end if;
  if auth.uid() is not null and not (public.is_staff(b.workspace_id) or public.is_own_provider(b.provider_id))
    then raise exception 'Not allowed'; end if;
  if auth.uid() is null and p_enforce_cutoff then
    select coalesce((settings->>'cancel_cutoff_hours')::int, 24) into cutoff from workspaces where id = b.workspace_id;
    if b.start_at - now() < make_interval(hours => cutoff) then return 'too_late'; end if;
  end if;
  update bookings set status = 'cancelled' where id = b.id;
  return 'cancelled';
end $$;

create function public.reschedule_booking(p_booking uuid, p_new_start timestamptz, p_enforce_cutoff boolean default true)
returns text language plpgsql security definer set search_path = public as $$
declare b bookings; s services; tz text; d date; cutoff int;
begin
  select * into b from bookings where id = p_booking and status = 'confirmed';
  if b.id is null then return 'not_found'; end if;
  if b.start_at is null or b.service_id is null then return 'legacy'; end if;
  if auth.uid() is not null and not (public.is_staff(b.workspace_id) or public.is_own_provider(b.provider_id))
    then raise exception 'Not allowed'; end if;
  if auth.uid() is null and p_enforce_cutoff then
    select coalesce((settings->>'cancel_cutoff_hours')::int, 24) into cutoff from workspaces where id = b.workspace_id;
    if b.start_at - now() < make_interval(hours => cutoff) then return 'too_late'; end if;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(b.provider_id::text, 0));
  select * into s from services where id = b.service_id;
  select timezone into tz from workspaces where id = b.workspace_id;
  d := (p_new_start at time zone tz)::date;

  -- Free the booking's own time for the check (same transaction, provider locked), put it back on failure.
  update bookings set status = 'cancelled' where id = b.id;
  if not exists (select 1 from public.bookable_times(b.service_id, d, d, b.provider_id) t where t.start_at = p_new_start) then
    update bookings set status = 'confirmed' where id = b.id;
    return 'unavailable';
  end if;
  update bookings
     set status = 'confirmed', start_at = p_new_start,
         end_at = p_new_start + make_interval(mins => s.duration_min), reminded = '{}'
   where id = b.id;
  return 'rescheduled';
end $$;

revoke execute on function public.cancel_service_booking(uuid, boolean), public.reschedule_booking(uuid, timestamptz, boolean) from public, anon;
grant execute on function public.cancel_service_booking(uuid, boolean), public.reschedule_booking(uuid, timestamptz, boolean) to authenticated, service_role;
