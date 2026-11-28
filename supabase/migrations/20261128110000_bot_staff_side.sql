-- Staff side of the bot (service role only): business info/FAQ, "Talk to staff" messages, an alert outbox
-- (so admins and tutors hear about bookings made anywhere, not only through the bot), and the tutor flow.
-- The outbox: triggers write `notifications`; the bot polls bot_pending_notifications, sends, then calls
-- bot_mark_delivered. Delivery targets are the chats linked in chat_links.
-- shortcut: tutor identity is "pick your name after unlocking with the tutor code" (trusted within a business);
--           staff edits made directly in the CRM (e.g. moving a booking) do not notify yet.

-- 1. Who changed a booking (drives who gets told) and which chat is which tutor ----------------------
alter table public.bookings add column changed_by text check (changed_by in ('parent','staff','provider'));
alter table public.chat_links add column provider_id uuid references public.providers(id) on delete set null;
create index chat_links_provider_idx on public.chat_links(provider_id);

-- 2. Messages ("Talk to staff") -----------------------------------------------------------------------
create table public.messages (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  contact_id   uuid not null references public.contacts(id) on delete cascade,
  direction    text not null check (direction in ('in','out')),
  body         text not null check (length(body) between 1 and 2000),
  sent_by_chat text,
  created_at   timestamptz not null default now()
);
create index messages_contact_idx on public.messages(workspace_id, contact_id, created_at desc);
create index messages_contact_fk_idx on public.messages(contact_id);
alter table public.messages enable row level security;
create policy messages_staff on public.messages for all
  using (public.is_staff(workspace_id)) with check (public.is_staff(workspace_id));
grant select, insert on public.messages to authenticated;
grant all on public.messages to service_role;

-- 3. Alert outbox -----------------------------------------------------------------------------------
create table public.notifications (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  audience     text not null check (audience in ('admin','provider','parent')),
  kind         text not null,
  provider_id  uuid references public.providers(id) on delete cascade,
  contact_id   uuid references public.contacts(id) on delete cascade,
  payload      jsonb not null default '{}',
  created_at   timestamptz not null default now(),
  delivered_at timestamptz
);
create index notifications_pending_idx on public.notifications(created_at) where delivered_at is null;
create index notifications_workspace_idx on public.notifications(workspace_id);
create index notifications_provider_idx on public.notifications(provider_id);
create index notifications_contact_idx on public.notifications(contact_id);
alter table public.notifications enable row level security;   -- no policies: service role only
revoke all on public.notifications from anon, authenticated;
grant all on public.notifications to service_role;

create function public._booking_payload(b bookings) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'booking_id', b.id, 'service', s.name, 'provider_id', b.provider_id, 'provider', p.name,
    'student', b.student_name, 'parent_name', c.name, 'parent_phone', c.phone,
    'start_at', b.start_at, 'end_at', b.end_at, 'mode', b.mode)
  from (select 1) x
  left join services s on s.id = b.service_id
  left join providers p on p.id = b.provider_id
  left join contacts c on c.id = b.parent_contact_id
$$;

-- Admin always hears; the tutor hears unless they did it; the parent hears unless they did it.
create function public._notify_booking(p_kind text, p_b bookings, p_actor text, p_extra jsonb default '{}')
returns void language plpgsql security definer set search_path = public as $$
declare pl jsonb := public._booking_payload(p_b) || coalesce(p_extra, '{}') || jsonb_build_object('actor', p_actor);
begin
  insert into notifications(workspace_id, audience, kind, provider_id, payload)
  values (p_b.workspace_id, 'admin', p_kind, p_b.provider_id, pl);
  if p_actor <> 'provider' and p_b.provider_id is not null then
    insert into notifications(workspace_id, audience, kind, provider_id, payload)
    values (p_b.workspace_id, 'provider', p_kind, p_b.provider_id, pl);
  end if;
  if p_actor <> 'parent' and p_b.parent_contact_id is not null then
    insert into notifications(workspace_id, audience, kind, contact_id, payload)
    values (p_b.workspace_id, 'parent', p_kind, p_b.parent_contact_id, pl);
  end if;
end $$;

-- reschedule_booking flips status temporarily while it checks the new time; it sets kopi.silent so those
-- internal flips do not look like a cancellation, and it sends its own "rescheduled" alert.
create function public.bookings_notify() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('kopi.silent', true), '') = '1' then return null; end if;
  if tg_op = 'INSERT' then
    if new.status = 'confirmed' and new.start_at is not null then
      perform public._notify_booking('booking_created', new, case when new.source = 'bot' then 'parent' else 'staff' end);
    end if;
  elsif old.status = 'confirmed' and new.status in ('cancelled', 'late_cancelled') and new.start_at is not null then
    perform public._notify_booking('booking_cancelled', new, coalesce(new.changed_by, 'staff'));
  end if;
  return null;
end $$;
create trigger bookings_notify_trg after insert or update on public.bookings
  for each row execute function public.bookings_notify();

create function public.leads_notify() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.source in ('bot', 'website') then
    insert into notifications(workspace_id, audience, kind, payload) values (new.workspace_id, 'admin', 'lead_created',
      jsonb_build_object('lead_id', new.id, 'parent_name', new.parent_name, 'student_name', new.student_name,
                         'phone', new.phone, 'level', new.level, 'subject', new.subject_code,
                         'preferred_time', new.preferred_time, 'source', new.source));
  end if;
  return null;
end $$;
create trigger leads_notify_trg after insert on public.leads for each row execute function public.leads_notify();

-- Where a parent contact can be reached (the chat they talk to the bot from).
create function public._contact_targets(p_workspace uuid, p_contact uuid)
returns table(channel_id uuid, channel_type text, chat_id text)
language sql stable security definer set search_path = public as $$
  select ch.id, ch.type, cl.chat_id from contacts c
  join chat_links cl on cl.workspace_id = c.workspace_id and cl.chat_id = c.chat_id
  join channels ch on ch.id = cl.channel_id and ch.type = c.channel and ch.status = 'active'
  where c.id = p_contact and c.workspace_id = p_workspace and c.chat_id is not null
$$;

create function public._notification_targets(p_workspace uuid, p_audience text, p_provider uuid, p_contact uuid)
returns table(channel_id uuid, channel_type text, chat_id text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if p_audience = 'admin' then
    return query select ch.id, ch.type, cl.chat_id from chat_links cl
                 join channels ch on ch.id = cl.channel_id and ch.status = 'active'
                 where cl.workspace_id = p_workspace and cl.role = 'admin';
  elsif p_audience = 'provider' then
    return query select ch.id, ch.type, cl.chat_id from chat_links cl
                 join channels ch on ch.id = cl.channel_id and ch.status = 'active'
                 where cl.workspace_id = p_workspace and cl.role = 'tutor' and cl.provider_id = p_provider;
  else
    return query select * from public._contact_targets(p_workspace, p_contact);
  end if;
end $$;

-- The bot polls this. A notification appears once per target chat; mark it delivered after sending.
create function public.bot_pending_notifications(p_limit int default 50)
returns table(notification_id uuid, workspace_id uuid, audience text, kind text, payload jsonb,
              channel_id uuid, channel_type text, chat_id text, created_at timestamptz)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
begin
  delete from notifications n where n.created_at < now() - interval '7 days';
  -- Nobody to tell (tutor/parent not linked to a chat): drop it so it cannot clog the queue.
  update notifications n set delivered_at = now()
   where n.delivered_at is null and n.audience in ('parent', 'provider')
     and not exists (select 1 from public._notification_targets(n.workspace_id, n.audience, n.provider_id, n.contact_id));
  return query
  select p.id, p.workspace_id, p.audience, p.kind, p.payload, t.channel_id, t.channel_type, t.chat_id, p.created_at
  from (select * from notifications n where n.delivered_at is null and n.created_at > now() - interval '24 hours'
        order by n.created_at limit least(greatest(p_limit, 1), 200)) p
  cross join lateral public._notification_targets(p.workspace_id, p.audience, p.provider_id, p.contact_id) t
  order by p.created_at;
end $$;

create function public.bot_mark_delivered(p_ids uuid[]) returns int
language sql security definer set search_path = public as $$
  with u as (update notifications set delivered_at = now() where id = any(p_ids) and delivered_at is null returning 1)
  select count(*)::int from u
$$;

-- 4. cancel / reschedule now record who acted and send the alerts ------------------------------------
drop function public.cancel_service_booking(uuid, boolean);
create function public.cancel_service_booking(p_booking uuid, p_enforce_cutoff boolean default true, p_actor text default null)
returns text language plpgsql security definer set search_path = public as $$
declare b bookings; cutoff int; actor text;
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
  actor := coalesce(p_actor, case
    when auth.uid() is not null then case when public.is_staff(b.workspace_id) then 'staff' else 'provider' end
    when p_enforce_cutoff then 'parent' else 'staff' end);
  update bookings set status = 'cancelled', changed_by = actor where id = b.id;
  return 'cancelled';
end $$;

drop function public.reschedule_booking(uuid, timestamptz, boolean);
create function public.reschedule_booking(p_booking uuid, p_new_start timestamptz, p_enforce_cutoff boolean default true, p_actor text default null)
returns text language plpgsql security definer set search_path = public as $$
declare b bookings; b2 bookings; s services; tz text; d date; cutoff int; actor text;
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
  actor := coalesce(p_actor, case
    when auth.uid() is not null then case when public.is_staff(b.workspace_id) then 'staff' else 'provider' end
    when p_enforce_cutoff then 'parent' else 'staff' end);

  perform pg_advisory_xact_lock(hashtextextended(b.provider_id::text, 0));
  select * into s from services where id = b.service_id;
  select timezone into tz from workspaces where id = b.workspace_id;
  d := (p_new_start at time zone tz)::date;

  perform set_config('kopi.silent', '1', true);
  update bookings set status = 'cancelled' where id = b.id;
  if not exists (select 1 from public.bookable_times(b.service_id, d, d, b.provider_id) t where t.start_at = p_new_start) then
    update bookings set status = 'confirmed' where id = b.id;
    perform set_config('kopi.silent', '', true);
    return 'unavailable';
  end if;
  begin
    update bookings
       set status = 'confirmed', start_at = p_new_start,
           end_at = p_new_start + make_interval(mins => s.duration_min), reminded = '{}', changed_by = actor
     where id = b.id;
  exception when exclusion_violation then
    update bookings set status = 'confirmed' where id = b.id;
    perform set_config('kopi.silent', '', true);
    return 'unavailable';
  end;
  perform set_config('kopi.silent', '', true);
  select * into b2 from bookings where id = b.id;
  perform public._notify_booking('booking_rescheduled', b2, actor, jsonb_build_object('old_start', b.start_at));
  return 'rescheduled';
end $$;

-- Parent actions pass their actor explicitly.
create or replace function public.bot_cancel(p_workspace uuid, p_contact uuid, p_booking uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from bookings where id = p_booking and workspace_id = p_workspace and parent_contact_id = p_contact)
    then return 'not_found'; end if;
  return public.cancel_service_booking(p_booking, true, 'parent');
end $$;

create or replace function public.bot_reschedule(p_workspace uuid, p_contact uuid, p_booking uuid, p_new_start timestamptz) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from bookings where id = p_booking and workspace_id = p_workspace and parent_contact_id = p_contact)
    then return 'not_found'; end if;
  return public.reschedule_booking(p_booking, p_new_start, true, 'parent');
end $$;

-- 5. Business info and FAQ ("ask a question") ---------------------------------------------------------
create function public.bot_get_info(p_workspace uuid)
returns table(name text, address text, phone text, hours text, timezone text, labels jsonb, settings jsonb)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select w.name, w.address, w.phone, w.hours, w.timezone, w.labels, w.settings from workspaces w where w.id = p_workspace;
end $$;

create function public.bot_get_faq(p_workspace uuid) returns table(id uuid, title text, keywords text[], answer text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select f.id, f.title, f.keywords, f.answer from faq f where f.workspace_id = p_workspace order by f.sort, f.title;
end $$;

-- 6. Talk to staff -------------------------------------------------------------------------------------
create function public.bot_send_staff_message(p_workspace uuid, p_contact uuid, p_body text) returns uuid
language plpgsql security definer set search_path = public as $$
declare m uuid; c contacts; body text := trim(coalesce(p_body, ''));
begin
  select * into c from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent';
  if c.id is null then raise exception 'Unknown contact'; end if;
  if body = '' or length(body) > 2000 then raise exception 'Message must be 1 to 2000 characters'; end if;
  insert into messages(workspace_id, contact_id, direction, body) values (p_workspace, p_contact, 'in', body) returning id into m;
  insert into notifications(workspace_id, audience, kind, contact_id, payload) values (p_workspace, 'admin', 'message_from_parent', p_contact,
    jsonb_build_object('message_id', m, 'contact_id', p_contact, 'parent_name', c.name, 'phone', c.phone, 'body', body));
  return m;
end $$;

-- Admin replies in the bot: logs it and says which chat(s) to send it to.
create function public.bot_reply_to_contact(p_workspace uuid, p_contact uuid, p_body text, p_admin_chat text default null)
returns table(channel_id uuid, channel_type text, chat_id text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare body text := trim(coalesce(p_body, ''));
begin
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact'; end if;
  if body = '' or length(body) > 2000 then raise exception 'Message must be 1 to 2000 characters'; end if;
  insert into messages(workspace_id, contact_id, direction, body, sent_by_chat) values (p_workspace, p_contact, 'out', body, p_admin_chat);
  return query select * from public._contact_targets(p_workspace, p_contact);
end $$;

-- 7. Tutor flow ------------------------------------------------------------------------------------------
create function public.bot_list_all_providers(p_workspace uuid) returns table(id uuid, name text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select p.id, p.name from providers p where p.workspace_id = p_workspace and p.active order by p.name;
end $$;

-- After /tutor CODE the tutor picks their name; this links the chat to that provider.
create function public.bot_link_provider(p_channel uuid, p_chat_id text, p_workspace uuid, p_provider uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace and active) then return false; end if;
  update chat_links set provider_id = p_provider
   where channel_id = p_channel and chat_id = p_chat_id and workspace_id = p_workspace and role = 'tutor';
  return found;
end $$;

create function public.bot_my_provider(p_channel uuid, p_chat_id text, p_workspace uuid)
returns table(provider_id uuid, provider_name text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select p.id, p.name from chat_links cl join providers p on p.id = cl.provider_id
               where cl.channel_id = p_channel and cl.chat_id = p_chat_id and cl.workspace_id = p_workspace and cl.role = 'tutor';
end $$;

create function public.bot_tutor_week(p_workspace uuid, p_provider uuid, p_from date default null, p_days int default 7)
returns table(booking_id uuid, student_name text, parent_name text, service_name text, start_at timestamptz, end_at timestamptz, mode text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare tz text; d date;
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace) then return; end if;
  select w.timezone into tz from workspaces w where w.id = p_workspace;
  d := coalesce(p_from, (now() at time zone tz)::date);
  return query select b.id, b.student_name, c.name, s.name, b.start_at, b.end_at, b.mode
               from bookings b
               left join services s on s.id = b.service_id
               left join contacts c on c.id = b.parent_contact_id
               where b.workspace_id = p_workspace and b.provider_id = p_provider and b.status = 'confirmed'
                 and b.start_at >= (d::timestamp at time zone tz)
                 and b.start_at <  ((d + least(greatest(p_days, 1), 31))::timestamp at time zone tz)
               order by b.start_at;
end $$;

-- What the tutor has set: weekly hours plus upcoming leave/extra days.
create function public.bot_tutor_hours(p_workspace uuid, p_provider uuid)
returns table(kind text, weekday int, day date, start_time time, end_time time)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare tz text;
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace) then return; end if;
  select w.timezone into tz from workspaces w where w.id = p_workspace;
  return query
    select 'weekly'::text, r.weekday, null::date, r.start_time, r.end_time from availability_rules r where r.provider_id = p_provider
    union all
    select e.kind, null::int, e.day, e.start_time, e.end_time from availability_exceptions e
      where e.provider_id = p_provider and e.day >= (now() at time zone tz)::date
    order by 1, 2, 3, 4;
end $$;

-- Replaces the tutor's weekly hours. p_rules = [{"weekday":1,"start":"09:00","end":"12:00"}, ...] (0 = Sunday).
-- A bad entry raises and leaves the old hours untouched.
create function public.bot_tutor_set_weekly_hours(p_workspace uuid, p_provider uuid, p_rules jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare r jsonb; n int := 0;
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace) then raise exception 'Unknown provider'; end if;
  if jsonb_typeof(p_rules) <> 'array' or jsonb_array_length(p_rules) > 28 then raise exception 'Rules must be a list of at most 28 entries'; end if;
  delete from availability_rules where provider_id = p_provider;
  for r in select * from jsonb_array_elements(p_rules) loop
    insert into availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
    values (p_workspace, p_provider, (r->>'weekday')::int, (r->>'start')::time, (r->>'end')::time);
    n := n + 1;
  end loop;
  return n;
end $$;

create function public.bot_tutor_add_off(p_workspace uuid, p_provider uuid, p_day date, p_start time default null, p_end time default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace) then raise exception 'Unknown provider'; end if;
  if (p_start is null) <> (p_end is null) then raise exception 'Give both start and end, or neither for the whole day'; end if;
  insert into availability_exceptions(workspace_id, provider_id, day, kind, start_time, end_time)
  values (p_workspace, p_provider, p_day, 'off', p_start, p_end);
end $$;

-- Extra hours on a date, repeated weekly for p_weeks (1 to 8).
create function public.bot_tutor_add_extra(p_workspace uuid, p_provider uuid, p_day date, p_start time, p_end time, p_weeks int default 1)
returns int language plpgsql security definer set search_path = public as $$
declare i int;
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace) then raise exception 'Unknown provider'; end if;
  if p_weeks not between 1 and 8 then raise exception 'Weeks must be 1 to 8'; end if;
  if p_start is null or p_end is null or p_end <= p_start then raise exception 'End must be after start'; end if;
  for i in 0..p_weeks - 1 loop
    insert into availability_exceptions(workspace_id, provider_id, day, kind, start_time, end_time)
    values (p_workspace, p_provider, p_day + 7 * i, 'extra', p_start, p_end);
  end loop;
  return p_weeks;
end $$;

create function public.bot_tutor_remove_exceptions(p_workspace uuid, p_provider uuid, p_day date) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from availability_exceptions where workspace_id = p_workspace and provider_id = p_provider and day = p_day;
  get diagnostics n = row_count;
  return n;
end $$;

-- The tutor cancels one of their own lessons: no cut-off, and the parent and admin are alerted.
create function public.bot_tutor_cancel(p_workspace uuid, p_provider uuid, p_booking uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from bookings where id = p_booking and workspace_id = p_workspace and provider_id = p_provider)
    then return 'not_found'; end if;
  return public.cancel_service_booking(p_booking, false, 'provider');
end $$;

-- 8. Grants ---------------------------------------------------------------------------------------------------
revoke execute on function
  public._booking_payload(bookings), public._notify_booking(text, bookings, text, jsonb), public.bookings_notify(),
  public.leads_notify(), public._contact_targets(uuid, uuid), public._notification_targets(uuid, text, uuid, uuid),
  public.bot_pending_notifications(int), public.bot_mark_delivered(uuid[]),
  public.bot_get_info(uuid), public.bot_get_faq(uuid),
  public.bot_send_staff_message(uuid, uuid, text), public.bot_reply_to_contact(uuid, uuid, text, text),
  public.bot_list_all_providers(uuid), public.bot_link_provider(uuid, text, uuid, uuid), public.bot_my_provider(uuid, text, uuid),
  public.bot_tutor_week(uuid, uuid, date, int), public.bot_tutor_hours(uuid, uuid),
  public.bot_tutor_set_weekly_hours(uuid, uuid, jsonb), public.bot_tutor_add_off(uuid, uuid, date, time, time),
  public.bot_tutor_add_extra(uuid, uuid, date, time, time, int), public.bot_tutor_remove_exceptions(uuid, uuid, date),
  public.bot_tutor_cancel(uuid, uuid, uuid)
from public, anon, authenticated;
grant execute on function
  public._booking_payload(bookings), public._notify_booking(text, bookings, text, jsonb), public.bookings_notify(),
  public.leads_notify(), public._contact_targets(uuid, uuid), public._notification_targets(uuid, text, uuid, uuid),
  public.bot_pending_notifications(int), public.bot_mark_delivered(uuid[]),
  public.bot_get_info(uuid), public.bot_get_faq(uuid),
  public.bot_send_staff_message(uuid, uuid, text), public.bot_reply_to_contact(uuid, uuid, text, text),
  public.bot_list_all_providers(uuid), public.bot_link_provider(uuid, text, uuid, uuid), public.bot_my_provider(uuid, text, uuid),
  public.bot_tutor_week(uuid, uuid, date, int), public.bot_tutor_hours(uuid, uuid),
  public.bot_tutor_set_weekly_hours(uuid, uuid, jsonb), public.bot_tutor_add_off(uuid, uuid, date, time, time),
  public.bot_tutor_add_extra(uuid, uuid, date, time, time, int), public.bot_tutor_remove_exceptions(uuid, uuid, date),
  public.bot_tutor_cancel(uuid, uuid, uuid)
to service_role;

revoke execute on function public.cancel_service_booking(uuid, boolean, text), public.reschedule_booking(uuid, timestamptz, boolean, text) from public, anon;
grant execute on function public.cancel_service_booking(uuid, boolean, text), public.reschedule_booking(uuid, timestamptz, boolean, text) to authenticated, service_role;
