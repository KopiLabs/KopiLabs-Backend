-- Books a service at a time the availability engine says is free (blueprint p.5).
-- Returns the booking id, or null when the time is not bookable (taken, off, outside hours).
-- A per-provider advisory lock serialises concurrent calls, so two parents tapping the same
-- time cannot both succeed: the second waits, re-checks bookable_times, and gets null.

create function public.book_service(
  p_service uuid, p_provider uuid, p_start timestamptz, p_student_name text,
  p_level text default '', p_mode text default 'centre',
  p_student_contact uuid default null, p_parent_contact uuid default null,
  p_bot_key text default null, p_source text default 'crm'
) returns uuid
language plpgsql security definer set search_path = public as $$
declare s services; tz text; d date; b uuid;
begin
  select * into s from services where id = p_service and active;
  if s.id is null then return null; end if;
  -- Signed-in callers must be owner/admin; the service role (bot, booking page) has no uid.
  if auth.uid() is not null and not public.is_staff(s.workspace_id) then raise exception 'Not allowed'; end if;

  perform pg_advisory_xact_lock(hashtextextended(p_provider::text, 0));

  select timezone into tz from workspaces where id = s.workspace_id;
  d := (p_start at time zone tz)::date;
  if not exists (select 1 from public.bookable_times(p_service, d, d, p_provider) t where t.start_at = p_start)
    then return null; end if;

  insert into bookings(workspace_id, provider_id, service_id, start_at, end_at, student_name, level, mode,
                       student_contact_id, parent_contact_id, bot_key, source)
  values (s.workspace_id, p_provider, p_service, p_start, p_start + make_interval(mins => s.duration_min),
          p_student_name, coalesce(p_level, ''), coalesce(p_mode, 'centre'),
          p_student_contact, p_parent_contact, p_bot_key, p_source)
  returning id into b;
  return b;
end $$;

revoke execute on function public.book_service(uuid, uuid, timestamptz, text, text, text, uuid, uuid, text, text) from public, anon;
grant execute on function public.book_service(uuid, uuid, timestamptz, text, text, text, uuid, uuid, text, text) to authenticated, service_role;
