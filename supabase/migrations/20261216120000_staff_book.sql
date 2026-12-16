-- Staff add a booking from the dashboard (phone call, walk-in, a chat that is not on the bot).
-- 1) book_service: a provider may now also book into THEIR OWN calendar (until now only owners and admins could), the same
--    rule cancel_service_booking and reschedule_booking already use. Nothing else about it changes.
-- 2) staff_book: finds the client by phone among this business's contacts (including people already on the bot, so they get the
--    confirmation), or creates them; then books through book_service (source 'crm', so the existing alerts fire).
--    Returns the booking and whether the client is on the bot (so the dashboard can say honestly when nobody can message them).
--    No consent is recorded (consent_at stays empty) because staff entry has no consent step.
CREATE OR REPLACE FUNCTION public.book_service(p_service uuid, p_provider uuid, p_start timestamp with time zone, p_student_name text, p_level text DEFAULT ''::text, p_mode text DEFAULT 'centre'::text, p_student_contact uuid DEFAULT NULL::uuid, p_parent_contact uuid DEFAULT NULL::uuid, p_bot_key text DEFAULT NULL::text, p_source text DEFAULT 'crm'::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s services; tz text; d date; b uuid;
begin
  select * into s from services where id = p_service and active;
  if s.id is null then return null; end if;
  if auth.uid() is not null and not (public.is_staff(s.workspace_id) or public.is_own_provider(p_provider)) then raise exception 'Not allowed'; end if;
  if cardinality(s.eligible_levels) > 0 and coalesce(trim(p_level), '') <> '' and not (trim(p_level) = any (s.eligible_levels))
    then raise exception 'Not eligible for this level'; end if;

  if s.is_trial and p_student_contact is not null then
    perform pg_advisory_xact_lock(hashtextextended(p_student_contact::text, 1));
    if exists (select 1 from bookings x where x.service_id = s.id and x.student_contact_id = p_student_contact and x.status <> 'cancelled')
      then raise exception 'Trial already used'; end if;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_provider::text, 0));

  select timezone into tz from workspaces where id = s.workspace_id;
  d := (p_start at time zone tz)::date;
  if not exists (select 1 from public.bookable_times(p_service, d, d, p_provider) t where t.start_at = p_start)
    then return null; end if;

  begin
    insert into bookings(workspace_id, provider_id, service_id, start_at, end_at, student_name, level, mode,
                         student_contact_id, parent_contact_id, bot_key, source, exclusive)
    values (s.workspace_id, p_provider, p_service, p_start, p_start + make_interval(mins => s.duration_min),
            p_student_name, coalesce(p_level, ''), coalesce(p_mode, 'centre'),
            p_student_contact, p_parent_contact, p_bot_key, p_source, s.capacity = 1)
    returning id into b;
  exception when exclusion_violation then
    return null;
  end;
  return b;
end $function$;

create function public.staff_book(p_workspace uuid, p_service uuid, p_provider uuid, p_start timestamptz,
                                  p_name text, p_phone text default null, p_email text default null, p_student_name text default null)
returns table(booking_id uuid, client_on_bot boolean)
language plpgsql security definer set search_path = public as $$
declare s services; v_name text := trim(coalesce(p_name, '')); v_phone text := trim(coalesce(p_phone, ''));
        pk text := nullif(public.phone_key(p_phone), '');
        v_email text := nullif(trim(coalesce(p_email, '')), '');
        v_student text; parent uuid; stu uuid; b uuid; on_bot boolean;
begin
  if auth.uid() is null or not (public.is_staff(p_workspace) or public.is_own_provider(p_provider)) then raise exception 'Not allowed'; end if;
  if v_name = '' or length(v_name) > 80 then raise exception 'A name is required'; end if;
  v_student := coalesce(nullif(trim(coalesce(p_student_name, '')), ''), v_name);
  if length(v_student) > 80 then raise exception 'Name is too long'; end if;
  if v_phone <> '' and (pk is null or length(pk) < 8 or length(pk) > 15) then raise exception 'Phone number looks wrong'; end if;
  if v_email is not null and (length(v_email) > 120 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$') then raise exception 'Email looks wrong'; end if;

  select * into s from services where id = p_service and workspace_id = p_workspace and active;
  if s.id is null then return; end if;
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace and active) then return; end if;

  -- the same person: by phone when there is one, else by exact name among contacts with no phone
  select c.id into parent from contacts c
   where c.workspace_id = p_workspace and c.kind = 'parent'
     and ((pk is not null and c.phone_key = pk) or (pk is null and coalesce(c.phone_key, '') = '' and lower(c.name) = lower(v_name)))
   order by (c.chat_id is not null) desc, c.created_at limit 1;
  if parent is null then
    insert into contacts(workspace_id, kind, name, phone, email, channel)
    values (p_workspace, 'parent', v_name, v_phone, coalesce(v_email, ''), 'crm') returning id into parent;
  elsif v_email is not null then
    update contacts set email = case when email = '' then v_email else email end where id = parent;
  end if;

  select c.id into stu from contacts c
   where c.workspace_id = p_workspace and c.kind = 'student' and c.parent_id = parent and lower(c.name) = lower(v_student);
  if stu is null then
    insert into contacts(workspace_id, kind, name, parent_id) values (p_workspace, 'student', v_student, parent) returning id into stu;
  end if;

  b := public.book_service(p_service, p_provider, p_start, v_student, '', 'centre', stu, parent, null, 'crm');
  if b is null then return; end if;
  select (chat_id is not null) into on_bot from contacts where id = parent;
  return query select b, coalesce(on_bot, false);
end $$;

revoke execute on function public.staff_book(uuid, uuid, uuid, timestamptz, text, text, text, text) from public, anon;
grant execute on function public.staff_book(uuid, uuid, uuid, timestamptz, text, text, text, text) to authenticated, service_role;
