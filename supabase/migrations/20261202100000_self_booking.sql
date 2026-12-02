-- Adults book for themselves (A-level, uni, language, music students). Until now every booking needed a separate student name.
-- Now a blank student name means "this lesson is for the person booking": the student is the booker. Nothing else changes
-- (the student record still hangs under the booker's contact, so reminders, "my lessons", claim links and alerts work as before).
-- shortcut: no "is_adult/self" flag on the booking; staff alerts for a self booking show the same name as student and parent.

-- bot_book: blank student name -> the contact's own name (the bot should pass the Telegram name to bot_get_or_create_contact).
create or replace function public.bot_book(p_workspace uuid, p_contact uuid, p_service uuid, p_provider uuid, p_start timestamptz,
                                           p_student_name text, p_level text default '', p_mode text default 'centre')
returns uuid language plpgsql security definer set search_path = public as $$
declare sc uuid; v_name text := trim(coalesce(p_student_name, '')); own text;
begin
  select c.name into own from contacts c where c.id = p_contact and c.workspace_id = p_workspace and c.kind = 'parent';
  if not found then raise exception 'Unknown contact'; end if;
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

-- web_book: blank student name -> the booker's name. Same signature and result as before.
create or replace function public.web_book(p_workspace uuid, p_service uuid, p_start timestamptz, p_provider uuid,
                                           p_parent_name text, p_phone text, p_email text, p_student_name text,
                                           p_level text default '', p_mode text default 'centre', p_consent boolean default false)
returns table(booking_id uuid, provider_id uuid, provider_name text, claim_code text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare s services; tz text; d date; prov uuid; pk text := public.phone_key(p_phone);
        parent uuid; stu uuid; b uuid; code text;
        v_parent text := trim(coalesce(p_parent_name, ''));
        v_student text := coalesce(nullif(trim(coalesce(p_student_name, '')), ''), trim(coalesce(p_parent_name, '')));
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

  delete from booking_claims where created_at < now() - interval '30 days';
  code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 20));
  insert into booking_claims(workspace_id, booking_id, code_hash, expires_at)
  values (p_workspace, b, encode(sha256(convert_to(code, 'UTF8')), 'hex'), least(now() + interval '24 hours', p_start));
  return query select b, prov, (select pr.name from providers pr where pr.id = prov), code;
end $$;
