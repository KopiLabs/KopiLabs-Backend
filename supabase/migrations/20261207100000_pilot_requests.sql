-- Bot builder's requests needed for the pilot (their numbering): #47 role check on replies, #37 one-time codes under a double tap,
-- #35 consent before a bot booking, #1 consent record, #2 PDPA contact, #33 ids in My bookings, #17 trial flag, #18 who can book,
-- #19 one trial per child, #22 minimum notice, #53 "talk to staff" thread state.

-- helper: is this chat an admin chat of this business? --------------------------------------------------
create function public._is_admin_chat(p_workspace uuid, p_chat_id text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from chat_links cl join channels ch on ch.id = cl.channel_id and ch.status = 'active'
                  where cl.workspace_id = p_workspace and cl.chat_id = p_chat_id and cl.role = 'admin')
$$;

-- #47 -----------------------------------------------------------------------------------------------
create or replace function public.bot_reply_to_contact(p_workspace uuid, p_contact uuid, p_body text, p_admin_chat text default null)
returns table(channel_id uuid, channel_type text, chat_id text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare body text := trim(coalesce(p_body, ''));
begin
  if not public._is_admin_chat(p_workspace, p_admin_chat) then raise exception 'Not allowed'; end if;
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact'; end if;
  if body = '' or length(body) > 2000 then raise exception 'Message must be 1 to 2000 characters'; end if;
  insert into messages(workspace_id, contact_id, direction, body, sent_by_chat) values (p_workspace, p_contact, 'out', body, p_admin_chat);
  return query select * from public._contact_targets(p_workspace, p_contact);
end $$;

-- #37: a used code stays used. Two taps at once: the second update waits for the first, then fails here and rolls back. ----
create function public._used_once() returns trigger language plpgsql set search_path = public as $$
begin raise exception 'This link was already used'; end $$;
create trigger booking_claims_used_once before update on public.booking_claims
  for each row when (old.used_at is not null and new.used_at is distinct from old.used_at) execute function public._used_once();
create trigger staff_invites_used_once before update on public.staff_invites
  for each row when (old.used_at is not null and new.used_at is distinct from old.used_at) execute function public._used_once();

-- #17, #18: trial flag and who can book (by level) -----------------------------------------------------
alter table public.services add column is_trial boolean not null default false,
                            add column eligible_levels text[] not null default '{}';     -- empty = anyone
update public.services set is_trial = true where lower(name) like 'trial%';
create function public.services_flag_trial() returns trigger language plpgsql set search_path = public as $$
begin if new.name = 'Trial class' then new.is_trial := true; end if; return new; end $$;   -- the template's starter trial
create trigger services_flag_trial before insert on public.services for each row execute function public.services_flag_trial();

drop function public.bot_list_services(uuid);
create function public.bot_list_services(p_workspace uuid)
returns table(id uuid, name text, duration_min int, price_cents int, mode text, capacity int,
              is_trial boolean, eligible_field text, eligible_values text[])
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select s.id, s.name, s.duration_min, s.price_cents, s.mode, s.capacity, s.is_trial,
                      case when cardinality(s.eligible_levels) > 0 then 'level' end, s.eligible_levels
               from services s where s.workspace_id = p_workspace and s.active order by s.name;
end $$;

-- #18, #19 enforced where every booking goes through. Level unknown (empty) is never refused.
-- shortcut: "one trial per child" follows the student record, so the same child booked from a different parent account is not caught.
create or replace function public.book_service(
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
  if auth.uid() is not null and not public.is_staff(s.workspace_id) then raise exception 'Not allowed'; end if;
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
end $$;

-- #22 minimum notice: settings.min_notice_minutes (0 by default). Applies to customers (bot, web); signed-in staff are exempt.
alter function public.bookable_times(uuid, date, date, uuid) rename to _bookable_times_all;
revoke execute on function public._bookable_times_all(uuid, date, date, uuid) from public, anon, authenticated;
create function public.bookable_times(p_service uuid, p_from date, p_to date, p_provider uuid default null)
returns table(provider_id uuid, start_at timestamptz, end_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare notice int := 0;
begin
  if auth.uid() is null then
    select case when (w.settings->>'min_notice_minutes') ~ '^[0-9]{1,5}$' then (w.settings->>'min_notice_minutes')::int else 0 end
      into notice from services s join workspaces w on w.id = s.workspace_id where s.id = p_service;
  end if;
  return query select t.provider_id, t.start_at, t.end_at from public._bookable_times_all(p_service, p_from, p_to, p_provider) t
               where t.start_at >= now() + make_interval(mins => coalesce(notice, 0));
end $$;
revoke execute on function public.bookable_times(uuid, date, date, uuid) from public, anon;
grant execute on function public.bookable_times(uuid, date, date, uuid) to authenticated, service_role;

-- #35 consent before a bot booking (web_book already refuses without it) ------------------------------
create or replace function public.bot_book(p_workspace uuid, p_contact uuid, p_service uuid, p_provider uuid, p_start timestamptz,
                                           p_student_name text, p_level text default '', p_mode text default 'centre')
returns uuid language plpgsql security definer set search_path = public as $$
declare sc uuid; v_name text := trim(coalesce(p_student_name, '')); own text; agreed timestamptz;
begin
  select c.name, c.consent_at into own, agreed from contacts c where c.id = p_contact and c.workspace_id = p_workspace and c.kind = 'parent';
  if not found then raise exception 'Unknown contact'; end if;
  if agreed is null then raise exception 'Consent is required'; end if;
  if v_name = '' and own <> 'Parent' then v_name := own; end if;       -- 'Parent' is the placeholder before we know a name
  if v_name = '' then raise exception 'Your name is required'; end if;
  if length(v_name) > 80 then raise exception 'Student name is required'; end if;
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

-- #1 which notice they agreed to, readable by the bot ---------------------------------------------------
create table public.consent_records (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  contact_id   uuid not null references public.contacts(id) on delete cascade,
  version      text not null default '',
  channel      text not null default '',
  text_hash    text not null default '',
  agreed_at    timestamptz not null default now()
);
create index consent_records_contact_idx on public.consent_records(workspace_id, contact_id, agreed_at desc);
alter table public.consent_records enable row level security;
revoke all on public.consent_records from anon, authenticated;
grant all on public.consent_records to service_role;

drop function public.bot_record_consent(uuid, uuid);
create function public.bot_record_consent(p_workspace uuid, p_contact uuid, p_version text default '',
                                          p_channel text default '', p_text_hash text default '')
returns void language plpgsql security definer set search_path = public as $$
begin
  update contacts set consent_at = coalesce(consent_at, now()) where id = p_contact and workspace_id = p_workspace;
  if not found then return; end if;
  -- one row per distinct notice; repeating "I agree" to the same notice adds nothing
  insert into consent_records(workspace_id, contact_id, version, channel, text_hash)
  select p_workspace, p_contact, left(coalesce(p_version, ''), 40), left(coalesce(p_channel, ''), 20), left(coalesce(p_text_hash, ''), 128)
  where not exists (select 1 from consent_records r where r.contact_id = p_contact and r.version = left(coalesce(p_version, ''), 40)
                      and r.channel = left(coalesce(p_channel, ''), 20) and r.text_hash = left(coalesce(p_text_hash, ''), 128));
end $$;

create function public.bot_get_consent(p_workspace uuid, p_contact uuid)
returns table(consent_at timestamptz, version text, channel text, text_hash text, agreed_at timestamptz)
language sql stable security definer set search_path = public as $$
  select c.consent_at, r.version, r.channel, r.text_hash, r.agreed_at
    from contacts c
    left join lateral (select * from consent_records x where x.contact_id = c.id order by x.agreed_at desc, x.id limit 1) r on true
   where c.id = p_contact and c.workspace_id = p_workspace
$$;

-- #2 who handles data requests, and the notice version -------------------------------------------------
alter table public.workspaces add column pdpa_contact_name text not null default '',
                              add column pdpa_contact_email text not null default '',
                              add column privacy_notice_version text not null default '1';
grant select (pdpa_contact_name, pdpa_contact_email, privacy_notice_version) on public.workspaces to authenticated;
grant update (pdpa_contact_name, pdpa_contact_email, privacy_notice_version) on public.workspaces to authenticated;

drop function public.bot_get_info(uuid);
create function public.bot_get_info(p_workspace uuid)
returns table(name text, address text, phone text, hours text, timezone text, labels jsonb, settings jsonb,
              pdpa_contact_name text, pdpa_contact_email text, privacy_notice_version text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select w.name, w.address, w.phone, w.hours, w.timezone, w.labels, w.settings,
                      w.pdpa_contact_name, w.pdpa_contact_email, w.privacy_notice_version
               from workspaces w where w.id = p_workspace;
end $$;

-- #33 ids in My bookings -------------------------------------------------------------------------------
drop function public.bot_my_bookings(uuid, uuid);
create function public.bot_my_bookings(p_workspace uuid, p_contact uuid)
returns table(booking_id uuid, service_name text, provider_name text, student_name text, start_at timestamptz, end_at timestamptz,
              mode text, service_id uuid, provider_id uuid, student_contact_id uuid)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select b.id, s.name, p.name, b.student_name, b.start_at, b.end_at, b.mode, b.service_id, b.provider_id, b.student_contact_id
               from bookings b
               left join services s on s.id = b.service_id
               left join providers p on p.id = b.provider_id
               where b.workspace_id = p_workspace and b.parent_contact_id = p_contact
                 and b.status = 'confirmed' and b.start_at >= now()
               order by b.start_at;
end $$;

-- #53 "talk to staff": who the parent is talking to, plus a small place for the bot's own ids and times ----
create table public.staff_threads (
  workspace_id  uuid not null references public.workspaces(id) on delete cascade,
  contact_id    uuid not null references public.contacts(id) on delete cascade,
  status        text not null default 'bot' check (status in ('bot','staff')),
  reason        text not null default '',
  handed_off_at timestamptz,
  assigned_to   text,                                   -- null in the pilot; claiming comes with staff replies
  closed_at     timestamptz,
  closed_by     text,                                   -- 'parent' or 'staff:<chat id>'
  bot_data      jsonb not null default '{}',            -- ids and times only: no message text, names or phones
  updated_at    timestamptz not null default now(),
  primary key (workspace_id, contact_id)
);
alter table public.staff_threads enable row level security;
revoke all on public.staff_threads from anon, authenticated;
grant all on public.staff_threads to service_role;

-- true = this call opened it; false = it was already with staff.
create function public.bot_open_thread(p_workspace uuid, p_contact uuid, p_reason text default '') returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact'; end if;
  insert into staff_threads(workspace_id, contact_id, status, reason, handed_off_at)
  values (p_workspace, p_contact, 'staff', left(coalesce(p_reason, ''), 100), now())
  on conflict (workspace_id, contact_id) do update
    set status = 'staff', reason = excluded.reason, handed_off_at = now(), assigned_to = null, closed_at = null, closed_by = null,
        bot_data = '{}', updated_at = now()
    where staff_threads.status <> 'staff';
  return found;
end $$;

-- p_staff_chat null = the parent ended it. true = this call closed it (whoever is first).
create function public.bot_close_thread(p_workspace uuid, p_contact uuid, p_staff_chat text default null) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if p_staff_chat is not null and not public._is_admin_chat(p_workspace, p_staff_chat) then raise exception 'Not allowed'; end if;
  update staff_threads set status = 'bot', closed_at = now(), updated_at = now(),
                           closed_by = case when p_staff_chat is null then 'parent' else 'staff:' || p_staff_chat end
   where workspace_id = p_workspace and contact_id = p_contact and status = 'staff';
  return found;
end $$;

create function public.bot_get_thread(p_workspace uuid, p_contact uuid)
returns table(status text, reason text, handed_off_at timestamptz, assigned_to text, closed_at timestamptz, closed_by text, bot_data jsonb)
language sql stable security definer set search_path = public as $$
  select t.status, t.reason, t.handed_off_at, t.assigned_to, t.closed_at, t.closed_by, t.bot_data
    from staff_threads t where t.workspace_id = p_workspace and t.contact_id = p_contact
$$;

-- Saved and read whole. false = no thread for this contact yet.
create function public.bot_set_thread_data(p_workspace uuid, p_contact uuid, p_data jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if p_data is null or jsonb_typeof(p_data) <> 'object' or octet_length(p_data::text) > 4000
    then raise exception 'Thread data must be a small JSON object'; end if;
  update staff_threads set bot_data = p_data, updated_at = now() where workspace_id = p_workspace and contact_id = p_contact;
  return found;
end $$;

-- access: bot/server functions are service role only --------------------------------------------------
revoke execute on function public._is_admin_chat(uuid, text), public._used_once(), public.services_flag_trial(),
  public.bot_list_services(uuid), public.bot_record_consent(uuid, uuid, text, text, text), public.bot_get_consent(uuid, uuid),
  public.bot_get_info(uuid), public.bot_my_bookings(uuid, uuid), public.bot_open_thread(uuid, uuid, text),
  public.bot_close_thread(uuid, uuid, text), public.bot_get_thread(uuid, uuid), public.bot_set_thread_data(uuid, uuid, jsonb)
from public, anon, authenticated;
grant execute on function public._is_admin_chat(uuid, text),
  public.bot_list_services(uuid), public.bot_record_consent(uuid, uuid, text, text, text), public.bot_get_consent(uuid, uuid),
  public.bot_get_info(uuid), public.bot_my_bookings(uuid, uuid), public.bot_open_thread(uuid, uuid, text),
  public.bot_close_thread(uuid, uuid, text), public.bot_get_thread(uuid, uuid), public.bot_set_thread_data(uuid, uuid, jsonb)
to service_role;
