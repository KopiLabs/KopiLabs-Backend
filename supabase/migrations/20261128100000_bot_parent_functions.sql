-- Parent-side bot functions (service role only). The bot first calls route_chat to learn the workspace,
-- then passes that workspace id to every function here. Each function re-checks that the contact,
-- service, provider or booking it receives belongs to that workspace, so a bot bug cannot cross businesses.
-- shortcut: no rate limiting on lead creation or booking attempts here; add it in the bot layer or a later migration.

-- PDPA (blueprint p.13): consent recorded per contact.
alter table public.contacts add column consent_at timestamptz;

create function public.bot_get_or_create_contact(p_workspace uuid, p_channel text, p_chat_id text,
                                                 p_name text default null, p_phone text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare c uuid;
begin
  if not exists (select 1 from workspaces where id = p_workspace) then raise exception 'Unknown workspace'; end if;
  if coalesce(p_channel, '') = '' or coalesce(p_chat_id, '') = '' then raise exception 'Channel and chat id are required'; end if;
  insert into contacts(workspace_id, kind, name, phone, channel, chat_id)
  values (p_workspace, 'parent', coalesce(nullif(trim(p_name), ''), 'Parent'), coalesce(trim(p_phone), ''), p_channel, p_chat_id)
  on conflict (workspace_id, channel, chat_id) where chat_id is not null do nothing
  returning id into c;
  if c is null then
    select id into c from contacts where workspace_id = p_workspace and channel = p_channel and chat_id = p_chat_id;
    -- Fill in a placeholder name / empty phone, never overwrite what staff or the parent already set.
    update contacts set
      name  = case when name = 'Parent' and nullif(trim(p_name), '') is not null then trim(p_name) else name end,
      phone = case when phone = '' and nullif(trim(p_phone), '') is not null then trim(p_phone) else phone end
    where id = c;
  end if;
  return c;
end $$;

create function public.bot_record_consent(p_workspace uuid, p_contact uuid) returns void
language sql security definer set search_path = public as $$
  update contacts set consent_at = coalesce(consent_at, now()) where id = p_contact and workspace_id = p_workspace
$$;

create function public.bot_list_services(p_workspace uuid)
returns table(id uuid, name text, duration_min int, price_cents int, mode text, capacity int)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select s.id, s.name, s.duration_min, s.price_cents, s.mode, s.capacity
               from services s where s.workspace_id = p_workspace and s.active order by s.name;
end $$;

create function public.bot_list_providers(p_workspace uuid, p_service uuid) returns table(id uuid, name text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select p.id, p.name from providers p
               join provider_services ps on ps.provider_id = p.id
               join services s on s.id = ps.service_id
               where s.id = p_service and s.workspace_id = p_workspace and p.workspace_id = p_workspace and p.active
               order by p.name;
end $$;

create function public.bot_available_times(p_workspace uuid, p_service uuid, p_from date, p_to date, p_provider uuid default null)
returns table(provider_id uuid, provider_name text, start_at timestamptz, end_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if not exists (select 1 from services where id = p_service and workspace_id = p_workspace) then return; end if;
  return query select t.provider_id, p.name, t.start_at, t.end_at
               from public.bookable_times(p_service, p_from, p_to, p_provider) t
               join providers p on p.id = t.provider_id and p.workspace_id = p_workspace
               order by t.start_at, p.name;
end $$;

-- Books for a parent: creates/reuses the student contact (linked to the parent), then book_service.
-- Returns the booking id, or null when the time is no longer free.
create function public.bot_book(p_workspace uuid, p_contact uuid, p_service uuid, p_provider uuid, p_start timestamptz,
                                p_student_name text, p_level text default '', p_mode text default 'centre')
returns uuid language plpgsql security definer set search_path = public as $$
declare sc uuid; v_name text := trim(coalesce(p_student_name, ''));
begin
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact'; end if;
  if v_name = '' or length(v_name) > 80 then raise exception 'Student name is required'; end if;
  if not exists (select 1 from services where id = p_service and workspace_id = p_workspace and active) then return null; end if;
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace and active) then return null; end if;

  select id into sc from contacts
   where workspace_id = p_workspace and kind = 'student' and parent_id = p_contact and lower(contacts.name) = lower(v_name);
  if sc is null then
    insert into contacts(workspace_id, kind, name, parent_id, level) values (p_workspace, 'student', v_name, p_contact, coalesce(p_level, ''))
    returning id into sc;
  end if;
  return public.book_service(p_service, p_provider, p_start, v_name, p_level, p_mode, sc, p_contact, null, 'bot');
end $$;

create function public.bot_my_bookings(p_workspace uuid, p_contact uuid)
returns table(booking_id uuid, service_name text, provider_name text, student_name text, start_at timestamptz, end_at timestamptz, mode text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select b.id, s.name, p.name, b.student_name, b.start_at, b.end_at, b.mode
               from bookings b
               left join services s on s.id = b.service_id
               left join providers p on p.id = b.provider_id
               where b.workspace_id = p_workspace and b.parent_contact_id = p_contact
                 and b.status = 'confirmed' and b.start_at >= now()
               order by b.start_at;
end $$;

-- A parent can only touch their own bookings. Results: cancelled / too_late / not_found / legacy.
create function public.bot_cancel(p_workspace uuid, p_contact uuid, p_booking uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from bookings where id = p_booking and workspace_id = p_workspace and parent_contact_id = p_contact)
    then return 'not_found'; end if;
  return public.cancel_service_booking(p_booking, true);
end $$;

-- Results: rescheduled / too_late / unavailable / not_found / legacy.
create function public.bot_reschedule(p_workspace uuid, p_contact uuid, p_booking uuid, p_new_start timestamptz) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from bookings where id = p_booking and workspace_id = p_workspace and parent_contact_id = p_contact)
    then return 'not_found'; end if;
  return public.reschedule_booking(p_booking, p_new_start, true);
end $$;

-- Free-trial sign-up from the bot becomes a lead in the first pipeline stage.
create function public.bot_create_lead(p_workspace uuid, p_contact uuid, p_parent_name text, p_student_name text, p_phone text,
                                       p_level text default '', p_subject text default '', p_preferred_time text default '')
returns uuid language plpgsql security definer set search_path = public as $$
declare l uuid;
begin
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact'; end if;
  if nullif(trim(p_parent_name), '') is null or nullif(trim(p_phone), '') is null then
    raise exception 'Parent name and phone are required'; end if;
  insert into leads(workspace_id, parent_name, student_name, phone, level, subject_code, preferred_time, source, contact_id)
  values (p_workspace, trim(p_parent_name), coalesce(trim(p_student_name), ''), trim(p_phone), coalesce(p_level, ''),
          coalesce(p_subject, ''), coalesce(p_preferred_time, ''), 'bot', p_contact)
  returning id into l;
  return l;
end $$;

-- Who should hear about new bookings, cancellations, leads and messages: the workspace's admin chats.
create function public.bot_notify_targets(p_workspace uuid)
returns table(channel_id uuid, channel_type text, chat_id text, role text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select ch.id, ch.type, cl.chat_id, cl.role
               from chat_links cl join channels ch on ch.id = cl.channel_id
               where cl.workspace_id = p_workspace and cl.role = 'admin' and ch.status = 'active';
end $$;

revoke execute on function
  public.bot_get_or_create_contact(uuid, text, text, text, text), public.bot_record_consent(uuid, uuid),
  public.bot_list_services(uuid), public.bot_list_providers(uuid, uuid), public.bot_available_times(uuid, uuid, date, date, uuid),
  public.bot_book(uuid, uuid, uuid, uuid, timestamptz, text, text, text), public.bot_my_bookings(uuid, uuid),
  public.bot_cancel(uuid, uuid, uuid), public.bot_reschedule(uuid, uuid, uuid, timestamptz),
  public.bot_create_lead(uuid, uuid, text, text, text, text, text, text), public.bot_notify_targets(uuid)
from public, anon, authenticated;
grant execute on function
  public.bot_get_or_create_contact(uuid, text, text, text, text), public.bot_record_consent(uuid, uuid),
  public.bot_list_services(uuid), public.bot_list_providers(uuid, uuid), public.bot_available_times(uuid, uuid, date, date, uuid),
  public.bot_book(uuid, uuid, uuid, uuid, timestamptz, text, text, text), public.bot_my_bookings(uuid, uuid),
  public.bot_cancel(uuid, uuid, uuid), public.bot_reschedule(uuid, uuid, uuid, timestamptz),
  public.bot_create_lead(uuid, uuid, text, text, text, text, text, text), public.bot_notify_targets(uuid)
to service_role;
