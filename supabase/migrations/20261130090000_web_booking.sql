-- Public booking page backend (blueprint p.5-6): book.kopilabs.sg/<slug>. The page's SERVER calls these with the service
-- role (never the browser): the same booking engine as the bot, so both always show the same free times.
-- Parents on the web have no chat, so they are identified by phone number. To stop someone attaching bookings to another
-- person's bot account by typing their number, a web booking only ever matches contacts that have no chat; staff can merge
-- duplicates later (blueprint: "merge duplicates by phone").
-- shortcut: phone matching knows Singapore numbers only (8 digits, optional 65 prefix); other countries match on all digits.
-- shortcut: no booking-management link for the parent yet (cancel/reschedule on the web needs a signed link); no email is sent.

-- 1. Bookings can come from the web --------------------------------------------------------------------
alter table public.bookings drop constraint bookings_source_check;
alter table public.bookings add constraint bookings_source_check check (source in ('bot','crm','web'));

create or replace function public.bookings_notify() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('kopi.silent', true), '') = '1' then return null; end if;
  if tg_op = 'INSERT' then
    if new.status = 'confirmed' and new.start_at is not null then
      perform public._notify_booking('booking_created', new, case when new.source in ('bot', 'web') then 'parent' else 'staff' end);
    end if;
  elsif old.status = 'confirmed' and new.status in ('cancelled', 'late_cancelled') and new.start_at is not null then
    perform public._notify_booking('booking_cancelled', new, coalesce(new.changed_by, 'staff'));
  end if;
  return null;
end $$;

-- 2. Phone matching ------------------------------------------------------------------------------------
create function public.phone_key(p text) returns text language sql immutable as $$
  select case when length(d) = 10 and left(d, 2) = '65' then substr(d, 3) else d end
  from (select regexp_replace(coalesce(p, ''), '\D', '', 'g') as d) x
$$;
alter table public.contacts add column phone_key text;
update public.contacts set phone_key = public.phone_key(phone);
create index contacts_phone_key_idx on public.contacts(workspace_id, phone_key) where phone_key <> '';
create function public.contacts_set_phone_key() returns trigger language plpgsql as $$
begin new.phone_key := public.phone_key(new.phone); return new; end $$;
create trigger contacts_phone_key before insert or update of phone on public.contacts
  for each row execute function public.contacts_set_phone_key();

-- 3. The page's functions (service role only) -----------------------------------------------------------
-- Public details of a business by its handle. Nothing private (no codes, no settings beyond what the page needs).
create function public.web_get_business(p_slug text)
returns table(workspace_id uuid, name text, short_name text, address text, phone text, hours text, timezone text,
              labels jsonb, branding jsonb, levels jsonb, cancel_cutoff_hours int)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select w.id, w.name, w.short_name, w.address, w.phone, w.hours, w.timezone, w.labels, w.branding,
                      w.settings->'levels',
                      case when (w.settings->>'cancel_cutoff_hours') ~ '^[0-9]{1,3}$' then (w.settings->>'cancel_cutoff_hours')::int else 24 end
               from workspaces w where w.slug = lower(trim(p_slug));
end $$;

-- Free times for the page. With a tutor chosen: that tutor's times. "Anyone": one row per start time with how many tutors are free
-- (provider_id and provider_name are null); web_book then picks a tutor.
create function public.web_available_times(p_workspace uuid, p_service uuid, p_from date, p_to date, p_provider uuid default null)
returns table(start_at timestamptz, end_at timestamptz, provider_id uuid, provider_name text, tutors_free int)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if not exists (select 1 from services where id = p_service and workspace_id = p_workspace and active) then return; end if;
  if p_provider is not null then
    return query select t.start_at, t.end_at, t.provider_id, p.name, 1
                 from public.bookable_times(p_service, p_from, p_to, p_provider) t
                 join providers p on p.id = t.provider_id and p.workspace_id = p_workspace
                 order by t.start_at;
  else
    return query select t.start_at, min(t.end_at), null::uuid, null::text, count(distinct t.provider_id)::int
                 from public.bookable_times(p_service, p_from, p_to) t
                 join providers p on p.id = t.provider_id and p.workspace_id = p_workspace
                 group by t.start_at order by t.start_at;
  end if;
end $$;

-- Books from the page. p_provider null = anyone: the free tutor with the fewest lessons that day (ties by id).
-- Returns the booking, or NO ROWS when the time is no longer free / the service or tutor is not this business's.
-- Consent must be true (the page shows the privacy notice and a tick box).
create function public.web_book(p_workspace uuid, p_service uuid, p_start timestamptz, p_provider uuid,
                                p_parent_name text, p_phone text, p_email text, p_student_name text,
                                p_level text default '', p_mode text default 'centre', p_consent boolean default false)
returns table(booking_id uuid, provider_id uuid, provider_name text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare s services; tz text; d date; prov uuid; pk text := public.phone_key(p_phone);
        parent uuid; stu uuid; b uuid;
        v_parent text := trim(coalesce(p_parent_name, '')); v_student text := trim(coalesce(p_student_name, ''));
        v_email text := nullif(trim(coalesce(p_email, '')), '');
begin
  if not coalesce(p_consent, false) then raise exception 'Consent is required'; end if;
  if v_parent = '' or length(v_parent) > 80 then raise exception 'Parent name is required'; end if;
  if v_student = '' or length(v_student) > 80 then raise exception 'Student name is required'; end if;
  if length(pk) < 8 or length(pk) > 15 then raise exception 'A valid phone number is required'; end if;
  if v_email is not null and (length(v_email) > 120 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$') then raise exception 'Email looks wrong'; end if;

  select * into s from services where id = p_service and workspace_id = p_workspace and active;
  if s.id is null then return; end if;
  select w.timezone into tz from workspaces w where w.id = p_workspace;
  d := (p_start at time zone tz)::date;

  if p_provider is null then
    select t.provider_id into prov from public.bookable_times(p_service, d, d) t
     where t.start_at = p_start
     order by (select count(*) from bookings x where x.provider_id = t.provider_id and x.status = 'confirmed'
                 and x.start_at >= (d::timestamp at time zone tz) and x.start_at < ((d + 1)::timestamp at time zone tz)), t.provider_id
     limit 1;
    if prov is null then return; end if;
  else
    prov := p_provider;
    if not exists (select 1 from providers where id = prov and workspace_id = p_workspace and active) then return; end if;
  end if;

  select c.id into parent from contacts c
   where c.workspace_id = p_workspace and c.kind = 'parent' and c.chat_id is null and c.phone_key = pk
   order by c.created_at limit 1;
  if parent is null then
    insert into contacts(workspace_id, kind, name, phone, email, channel, consent_at)
    values (p_workspace, 'parent', v_parent, trim(p_phone), coalesce(v_email, ''), 'web', now()) returning id into parent;
  else
    update contacts set consent_at = coalesce(consent_at, now()),
                        email = case when email = '' and v_email is not null then v_email else email end
     where id = parent;
  end if;

  select c.id into stu from contacts c
   where c.workspace_id = p_workspace and c.kind = 'student' and c.parent_id = parent and lower(c.name) = lower(v_student);
  if stu is null then
    insert into contacts(workspace_id, kind, name, parent_id, level) values (p_workspace, 'student', v_student, parent, coalesce(p_level, ''))
    returning id into stu;
  end if;

  b := public.book_service(p_service, prov, p_start, v_student, p_level, p_mode, stu, parent, null, 'web');
  if b is null then return; end if;
  return query select b, prov, (select pr.name from providers pr where pr.id = prov);
end $$;

revoke execute on function public.web_get_business(text), public.web_available_times(uuid, uuid, date, date, uuid),
  public.web_book(uuid, uuid, timestamptz, uuid, text, text, text, text, text, text, boolean) from public, anon, authenticated;
grant execute on function public.web_get_business(text), public.web_available_times(uuid, uuid, date, date, uuid),
  public.web_book(uuid, uuid, timestamptz, uuid, text, text, text, text, text, text, boolean) to service_role;
