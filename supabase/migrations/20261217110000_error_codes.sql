-- A stable code on every refusal the bot or website recognises (GitHub issue #58). The code is in HINT; no message changes,
-- so anything matching on the text keeps working. Each function below is its current definition plus "using hint = ..."
-- (generated with pg_get_functiondef; create or replace keeps the existing grants).

CREATE OR REPLACE FUNCTION public._bookable_times_all(p_service uuid, p_from date, p_to date, p_provider uuid DEFAULT NULL::uuid)
 RETURNS TABLE(provider_id uuid, start_at timestamp with time zone, end_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare s services; tz text; dur interval; wbuf int; buf int;
begin
  select * into s from services where id = p_service and active;
  if s.id is null then return; end if;
  if auth.uid() is not null and not public.is_member(s.workspace_id) then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public._used_once()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin raise exception 'This link was already used' using hint = 'link_used'; end $function$
;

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
  if auth.uid() is not null and not (public.is_staff(s.workspace_id) or public.is_own_provider(p_provider)) then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
  if cardinality(s.eligible_levels) > 0 and coalesce(trim(p_level), '') <> '' and not (trim(p_level) = any (s.eligible_levels))
    then raise exception 'Not eligible for this level' using hint = 'not_eligible'; end if;

  if s.is_trial and p_student_contact is not null then
    perform pg_advisory_xact_lock(hashtextextended(p_student_contact::text, 1));
    if exists (select 1 from bookings x where x.service_id = s.id and x.student_contact_id = p_student_contact and x.status <> 'cancelled')
      then raise exception 'Trial already used' using hint = 'trial_used'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_book(p_workspace uuid, p_contact uuid, p_service uuid, p_provider uuid, p_start timestamp with time zone, p_student_name text, p_level text DEFAULT ''::text, p_mode text DEFAULT 'centre'::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare sc uuid; v_name text := trim(coalesce(p_student_name, '')); own text; agreed timestamptz;
begin
  select c.name, c.consent_at into own, agreed from contacts c where c.id = p_contact and c.workspace_id = p_workspace and c.kind = 'parent';
  if not found then raise exception 'Unknown contact' using hint = 'unknown_contact'; end if;
  if agreed is null then raise exception 'Consent is required' using hint = 'consent_required'; end if;
  if v_name = '' and own <> 'Parent' then v_name := own; end if;       -- 'Parent' is the placeholder before we know a name
  if v_name = '' then raise exception 'Your name is required' using hint = 'name_required'; end if;
  if length(v_name) > 80 then raise exception 'Student name is required' using hint = 'name_required'; end if;
  if not exists (select 1 from services where id = p_service and workspace_id = p_workspace and active) then return null; end if;
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace and active) then return null; end if;

  select id into sc from contacts
   where workspace_id = p_workspace and kind = 'student' and parent_id = p_contact and lower(contacts.name) = lower(v_name);
  if sc is null then
    insert into contacts(workspace_id, kind, name, parent_id, level) values (p_workspace, 'student', v_name, p_contact, coalesce(p_level, ''))
    returning id into sc;
  end if;
  return public.book_service(p_service, p_provider, p_start, v_name, p_level, p_mode, sc, p_contact, null, 'bot');
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_claim_booking(p_channel uuid, p_chat_id text, p_code text)
 RETURNS TABLE(workspace_id uuid, workspace_name text, booking_id uuid, contact_id uuid, student_first_name text, service_name text, provider_name text, start_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare cl booking_claims; b bookings; ch channels; code text := upper(trim(coalesce(p_code, ''))); pc uuid; stu uuid;
begin
  delete from code_attempts where tried_at < now() - interval '1 day';
  if (select count(*) from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id
        and a.tried_at > now() - interval '15 minutes') >= 5
    then raise exception 'Too many attempts, try again later' using hint = 'too_many_attempts'; end if;
  select * into ch from channels c where c.id = p_channel and c.status = 'active';
  if ch.id is null then raise exception 'Unknown channel'; end if;

  select * into cl from booking_claims x
   where x.code_hash = encode(sha256(convert_to(code, 'UTF8')), 'hex') and x.used_at is null and x.expires_at > now();
  if cl.id is not null then
    select * into b from bookings x where x.id = cl.booking_id and x.status = 'confirmed' and x.start_at > now();
  end if;
  if cl.id is null or b.id is null or code = '' or (ch.workspace_id is not null and ch.workspace_id <> cl.workspace_id) then
    insert into code_attempts(channel_id, chat_id) values (p_channel, p_chat_id);
    return;
  end if;

  update booking_claims set used_at = now(), used_by_chat = p_chat_id where id = cl.id;
  delete from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id;

  pc := public.bot_get_or_create_contact(cl.workspace_id, ch.type, p_chat_id);
  select c.id into stu from contacts c
   where c.workspace_id = cl.workspace_id and c.kind = 'student' and c.parent_id = pc and lower(c.name) = lower(b.student_name);
  if stu is null then
    insert into contacts(workspace_id, kind, name, parent_id, level) values (cl.workspace_id, 'student', b.student_name, pc, b.level)
    returning id into stu;
  end if;
  update bookings set parent_contact_id = pc, student_contact_id = stu where id = b.id;
  perform public._link_chat(p_channel, p_chat_id, cl.workspace_id, 'parent');

  return query select cl.workspace_id, (select w.name from workspaces w where w.id = cl.workspace_id), b.id, pc,
                      split_part(b.student_name, ' ', 1),
                      (select s.name from services s where s.id = b.service_id),
                      (select p.name from providers p where p.id = b.provider_id), b.start_at;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_close_thread(p_workspace uuid, p_contact uuid, p_staff_chat text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_staff_chat is not null and not public._is_admin_chat(p_workspace, p_staff_chat) then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
  update staff_threads set status = 'bot', closed_at = now(), updated_at = now(),
                           closed_by = case when p_staff_chat is null then 'parent' else 'staff:' || p_staff_chat end
   where workspace_id = p_workspace and contact_id = p_contact and status = 'staff';
  return found;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_create_lead(p_workspace uuid, p_contact uuid, p_parent_name text, p_student_name text, p_phone text, p_level text DEFAULT ''::text, p_subject text DEFAULT ''::text, p_preferred_time text DEFAULT ''::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare l uuid;
begin
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact' using hint = 'unknown_contact'; end if;
  if nullif(trim(p_parent_name), '') is null or nullif(trim(p_phone), '') is null then
    raise exception 'Parent name and phone are required'; end if;
  insert into leads(workspace_id, parent_name, student_name, phone, level, subject_code, preferred_time, source, contact_id)
  values (p_workspace, trim(p_parent_name), coalesce(trim(p_student_name), ''), trim(p_phone), coalesce(p_level, ''),
          coalesce(p_subject, ''), coalesce(p_preferred_time, ''), 'bot', p_contact)
  returning id into l;
  return l;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_create_staff_invite(p_channel uuid, p_chat_id text, p_workspace uuid, p_role text DEFAULT 'tutor'::text, p_provider uuid DEFAULT NULL::uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare code text;
begin
  if not exists (select 1 from chat_links where channel_id = p_channel and chat_id = p_chat_id
                   and workspace_id = p_workspace and role = 'admin')
    then raise exception 'Only an admin chat can invite staff' using hint = 'not_admin_chat'; end if;
  if p_role <> 'tutor' then raise exception 'Only tutor invites can be created here'; end if;
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace and active)
    then raise exception 'Unknown provider' using hint = 'unknown_provider'; end if;
  delete from staff_invites where created_at < now() - interval '30 days';
  delete from staff_invites where workspace_id = p_workspace and provider_id = p_provider and used_at is null;
  if (select count(*) from staff_invites where workspace_id = p_workspace and used_at is null and expires_at > now()) >= 50
    then raise exception 'Too many open invites' using hint = 'too_many_invites'; end if;
  code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  insert into staff_invites(workspace_id, code_hash, role, provider_id, created_by_chat)
  values (p_workspace, encode(sha256(convert_to(code, 'UTF8')), 'hex'), 'tutor', p_provider, p_chat_id);
  return code;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_log_thread_event(p_workspace uuid, p_contact uuid, p_event text, p_reason text DEFAULT NULL::text, p_staff_chat text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid;
begin
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact' using hint = 'unknown_contact'; end if;
  if p_event is null or p_event not in ('handed_off','no_staff','send_failed','stuck','resumed','parent_ended')
    then raise exception 'Unknown event'; end if;
  if char_length(p_reason) > 50 then raise exception 'Reason too long'; end if;
  if p_staff_chat is not null and p_event <> 'resumed' then raise exception 'Staff chat only for resumed'; end if;
  insert into thread_events(workspace_id, contact_id, event, reason, staff_chat)
  values (p_workspace, p_contact, p_event, nullif(p_reason, ''), p_staff_chat)
  returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_open_thread(p_workspace uuid, p_contact uuid, p_reason text DEFAULT ''::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact' using hint = 'unknown_contact'; end if;
  insert into staff_threads(workspace_id, contact_id, status, reason, handed_off_at)
  values (p_workspace, p_contact, 'staff', left(coalesce(p_reason, ''), 100), now())
  on conflict (workspace_id, contact_id) do update
    set status = 'staff', reason = excluded.reason, handed_off_at = now(), assigned_to = null, closed_at = null, closed_by = null,
        bot_data = '{}', updated_at = now()
    where staff_threads.status <> 'staff';
  return found;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_reply_to_contact(p_workspace uuid, p_contact uuid, p_body text, p_admin_chat text DEFAULT NULL::text)
 RETURNS TABLE(channel_id uuid, channel_type text, chat_id text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare body text := trim(coalesce(p_body, ''));
begin
  if not public._is_admin_chat(p_workspace, p_admin_chat) then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact' using hint = 'unknown_contact'; end if;
  if body = '' or length(body) > 2000 then raise exception 'Message must be 1 to 2000 characters'; end if;
  insert into messages(workspace_id, contact_id, direction, body, sent_by_chat) values (p_workspace, p_contact, 'out', body, p_admin_chat);
  return query select * from public._contact_targets(p_workspace, p_contact);
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_revoke_staff_chat(p_workspace uuid, p_by_channel uuid, p_by_chat text, p_target_channel uuid, p_target_chat text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not exists (select 1 from chat_links where channel_id = p_by_channel and chat_id = p_by_chat
                   and workspace_id = p_workspace and role = 'admin')
    then raise exception 'Only an admin chat can remove staff' using hint = 'not_admin_chat'; end if;
  if p_by_channel = p_target_channel and p_by_chat = p_target_chat then raise exception 'You cannot remove yourself' using hint = 'cannot_remove_self'; end if;
  update chat_links set role = 'parent', provider_id = null
   where channel_id = p_target_channel and chat_id = p_target_chat and workspace_id = p_workspace and role in ('tutor', 'admin');
  return found;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_send_staff_message(p_workspace uuid, p_contact uuid, p_body text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare m uuid; c contacts; body text := trim(coalesce(p_body, ''));
begin
  select * into c from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent';
  if c.id is null then raise exception 'Unknown contact' using hint = 'unknown_contact'; end if;
  if body = '' or length(body) > 2000 then raise exception 'Message must be 1 to 2000 characters'; end if;
  insert into messages(workspace_id, contact_id, direction, body) values (p_workspace, p_contact, 'in', body) returning id into m;
  insert into notifications(workspace_id, audience, kind, contact_id, payload) values (p_workspace, 'admin', 'message_from_parent', p_contact,
    jsonb_build_object('message_id', m, 'contact_id', p_contact, 'parent_name', c.name, 'phone', c.phone, 'body', body));
  return m;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_set_student_level(p_workspace uuid, p_contact uuid, p_student uuid, p_level text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_level text := trim(coalesce(p_level, '')); agreed timestamptz;
begin
  if v_level = '' or length(v_level) > 40 then raise exception 'Level is required'; end if;
  select c.consent_at into agreed from contacts c where c.id = p_contact and c.workspace_id = p_workspace and c.kind = 'parent';
  if not found then return 'not_found'; end if;
  if agreed is null then raise exception 'Consent is required' using hint = 'consent_required'; end if;
  update contacts
     set level = v_level, custom = coalesce(custom, '{}'::jsonb) || jsonb_build_object('level_set_at', now())
   where id = p_student and workspace_id = p_workspace and kind = 'student' and parent_id = p_contact;
  if not found then return 'not_found'; end if;
  return 'saved';
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_tutor_add_extra(p_workspace uuid, p_provider uuid, p_day date, p_start time without time zone, p_end time without time zone, p_weeks integer DEFAULT 1)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare i int;
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace) then raise exception 'Unknown provider' using hint = 'unknown_provider'; end if;
  if p_weeks not between 1 and 8 then raise exception 'Weeks must be 1 to 8'; end if;
  if p_start is null or p_end is null or p_end <= p_start then raise exception 'End must be after start'; end if;
  for i in 0..p_weeks - 1 loop
    insert into availability_exceptions(workspace_id, provider_id, day, kind, start_time, end_time)
    values (p_workspace, p_provider, p_day + 7 * i, 'extra', p_start, p_end);
  end loop;
  return p_weeks;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_tutor_add_off(p_workspace uuid, p_provider uuid, p_day date, p_start time without time zone DEFAULT NULL::time without time zone, p_end time without time zone DEFAULT NULL::time without time zone)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace) then raise exception 'Unknown provider' using hint = 'unknown_provider'; end if;
  if (p_start is null) <> (p_end is null) then raise exception 'Give both start and end, or neither for the whole day'; end if;
  insert into availability_exceptions(workspace_id, provider_id, day, kind, start_time, end_time)
  values (p_workspace, p_provider, p_day, 'off', p_start, p_end);
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_tutor_set_weekly_hours(p_workspace uuid, p_provider uuid, p_rules jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb; n int := 0;
begin
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace) then raise exception 'Unknown provider' using hint = 'unknown_provider'; end if;
  if jsonb_typeof(p_rules) <> 'array' or jsonb_array_length(p_rules) > 28 then raise exception 'Rules must be a list of at most 28 entries'; end if;
  delete from availability_rules where provider_id = p_provider;
  for r in select * from jsonb_array_elements(p_rules) loop
    insert into availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
    values (p_workspace, p_provider, (r->>'weekday')::int, (r->>'start')::time, (r->>'end')::time);
    n := n + 1;
  end loop;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_use_staff_invite(p_channel uuid, p_chat_id text, p_code text)
 RETURNS TABLE(workspace_id uuid, role text, provider_id uuid, provider_name text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare inv staff_invites; code text := upper(trim(coalesce(p_code, ''))); pname text;
begin
  delete from code_attempts where tried_at < now() - interval '1 day';
  if (select count(*) from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id
        and a.tried_at > now() - interval '15 minutes') >= 5
    then raise exception 'Too many attempts, try again later' using hint = 'too_many_attempts'; end if;

  select * into inv from staff_invites i
   where i.code_hash = encode(sha256(convert_to(code, 'UTF8')), 'hex') and i.used_at is null and i.expires_at > now();
  if inv.id is null or code = '' then
    insert into code_attempts(channel_id, chat_id) values (p_channel, p_chat_id);
    return;
  end if;
  if exists (select 1 from chat_links cl where cl.channel_id = p_channel and cl.chat_id = p_chat_id
               and cl.workspace_id = inv.workspace_id and cl.role = 'admin')
    then raise exception 'This chat is already an admin chat' using hint = 'already_admin'; end if;

  update staff_invites set used_at = now(), used_by_chat = p_chat_id where id = inv.id;
  delete from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id;
  perform public._link_chat(p_channel, p_chat_id, inv.workspace_id, inv.role);
  update chat_links set provider_id = inv.provider_id
   where channel_id = p_channel and chat_id = p_chat_id and workspace_id = inv.workspace_id;
  select p.name into pname from providers p where p.id = inv.provider_id;
  return query select inv.workspace_id, inv.role, inv.provider_id, pname;
end $function$
;

CREATE OR REPLACE FUNCTION public.cancel_service_booking(p_booking uuid, p_enforce_cutoff boolean DEFAULT true, p_actor text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare b bookings; cutoff int; actor text;
begin
  select * into b from bookings where id = p_booking and status = 'confirmed';
  if b.id is null then return 'not_found'; end if;
  if b.start_at is null then return 'legacy'; end if;
  if auth.uid() is not null and not (public.is_staff(b.workspace_id) or public.is_own_provider(b.provider_id))
    then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
  if auth.uid() is null and p_enforce_cutoff then
    select coalesce((settings->>'cancel_cutoff_hours')::int, 24) into cutoff from workspaces where id = b.workspace_id;
    if b.start_at - now() < make_interval(hours => cutoff) then return 'too_late'; end if;
  end if;
  actor := coalesce(p_actor, case
    when auth.uid() is not null then case when public.is_staff(b.workspace_id) then 'staff' else 'provider' end
    when p_enforce_cutoff then 'parent' else 'staff' end);
  update bookings set status = 'cancelled', changed_by = actor where id = b.id;
  return 'cancelled';
end $function$
;

CREATE OR REPLACE FUNCTION public.request_id_check(p_workspace uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st text;
begin
  if auth.uid() is null or not public.is_owner(p_workspace) then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
  select id_check_status into st from tutor_profiles where workspace_id = p_workspace;
  if st is null then raise exception 'Save your profile first'; end if;
  if st in ('none', 'rejected') then
    update tutor_profiles set id_check_status = 'pending', updated_at = now() where workspace_id = p_workspace;
    return 'pending';
  end if;
  return st;
end $function$
;

CREATE OR REPLACE FUNCTION public.reschedule_booking(p_booking uuid, p_new_start timestamp with time zone, p_enforce_cutoff boolean DEFAULT true, p_actor text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare b bookings; b2 bookings; s services; tz text; d date; cutoff int; actor text;
begin
  select * into b from bookings where id = p_booking and status = 'confirmed';
  if b.id is null then return 'not_found'; end if;
  if b.start_at is null or b.service_id is null then return 'legacy'; end if;
  if auth.uid() is not null and not (public.is_staff(b.workspace_id) or public.is_own_provider(b.provider_id))
    then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public.save_tutor_profile(p_workspace uuid, p_headline text, p_bio text, p_subjects text[], p_levels text[], p_areas text[], p_online boolean, p_in_person boolean, p_rate_cents integer, p_experience_years integer, p_teaches_minors boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare prov uuid; subj text[]; ar text[];
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  if not exists (select 1 from workspaces w where w.id = p_workspace and w.type = 'solo') or not public.is_owner(p_workspace)
    then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
  select id into prov from providers where workspace_id = p_workspace and user_id = auth.uid();
  if prov is null then raise exception 'Not allowed' using hint = 'not_allowed'; end if;

  select coalesce(array_agg(distinct s), '{}') into subj from (select left(trim(x), 40) s from unnest(coalesce(p_subjects, '{}')) x) q where s <> '';
  select coalesce(array_agg(distinct s), '{}') into ar   from (select left(trim(x), 40) s from unnest(coalesce(p_areas, '{}'))    x) q where s <> '';
  if cardinality(subj) > 20 or cardinality(ar) > 10 then raise exception 'Too many subjects or areas'; end if;

  insert into tutor_profiles(provider_id, workspace_id, headline, bio, subjects, levels, areas, online, in_person, rate_cents,
                             experience_years, teaches_minors)
  values (prov, p_workspace, left(trim(coalesce(p_headline, '')), 100), left(trim(coalesce(p_bio, '')), 1500), subj,
          coalesce(p_levels, '{}'), ar, coalesce(p_online, false), coalesce(p_in_person, true), coalesce(p_rate_cents, 0),
          coalesce(p_experience_years, 0), coalesce(p_teaches_minors, true))
  on conflict (provider_id) do update set
    headline = excluded.headline, bio = excluded.bio, subjects = excluded.subjects, levels = excluded.levels, areas = excluded.areas,
    online = excluded.online, in_person = excluded.in_person, rate_cents = excluded.rate_cents,
    experience_years = excluded.experience_years, teaches_minors = excluded.teaches_minors, updated_at = now();
  perform public._tutor_relist_check(p_workspace);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_book(p_workspace uuid, p_service uuid, p_provider uuid, p_start timestamp with time zone, p_name text, p_phone text DEFAULT NULL::text, p_email text DEFAULT NULL::text, p_student_name text DEFAULT NULL::text)
 RETURNS TABLE(booking_id uuid, client_on_bot boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s services; v_name text := trim(coalesce(p_name, '')); v_phone text := trim(coalesce(p_phone, ''));
        pk text := nullif(public.phone_key(p_phone), '');
        v_email text := nullif(trim(coalesce(p_email, '')), '');
        v_student text; parent uuid; stu uuid; b uuid; on_bot boolean;
begin
  if auth.uid() is null or not (public.is_staff(p_workspace) or public.is_own_provider(p_provider)) then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public.unlock_role(p_channel uuid, p_chat_id text, p_code text)
 RETURNS TABLE(workspace_id uuid, role text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare w workspaces; code text := upper(trim(coalesce(p_code, ''))); r text;
begin
  delete from code_attempts where tried_at < now() - interval '1 day';
  if (select count(*) from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id
        and a.tried_at > now() - interval '15 minutes') >= 5
    then raise exception 'Too many attempts, try again later' using hint = 'too_many_attempts'; end if;

  select * into w from workspaces x where x.tutor_code = code or x.admin_code = code limit 1;
  if w.id is null or code = '' then
    insert into code_attempts(channel_id, chat_id) values (p_channel, p_chat_id);
    return;
  end if;
  r := case when w.admin_code = code then 'admin' else 'tutor' end;
  delete from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id;
  perform public._link_chat(p_channel, p_chat_id, w.id, r);
  return query select w.id, r;
end $function$
;

CREATE OR REPLACE FUNCTION public.web_book(p_workspace uuid, p_service uuid, p_start timestamp with time zone, p_provider uuid, p_parent_name text, p_phone text, p_email text, p_student_name text, p_level text DEFAULT ''::text, p_mode text DEFAULT 'centre'::text, p_consent boolean DEFAULT false)
 RETURNS TABLE(booking_id uuid, provider_id uuid, provider_name text, claim_code text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare s services; tz text; d date; prov uuid; pk text := public.phone_key(p_phone);
        parent uuid; stu uuid; b uuid; code text;
        v_parent text := trim(coalesce(p_parent_name, ''));
        v_student text := coalesce(nullif(trim(coalesce(p_student_name, '')), ''), trim(coalesce(p_parent_name, '')));
        v_email text := nullif(trim(coalesce(p_email, '')), '');
begin
  if not coalesce(p_consent, false) then raise exception 'Consent is required' using hint = 'consent_required'; end if;
  if v_parent = '' or length(v_parent) > 80 then raise exception 'Parent name is required' using hint = 'name_required'; end if;
  if v_student = '' or length(v_student) > 80 then raise exception 'Student name is required' using hint = 'name_required'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public.workspace_codes(p_workspace uuid)
 RETURNS TABLE(tutor_code text, admin_code text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.is_staff(p_workspace) then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
  return query select w.tutor_code, case when public.is_owner(p_workspace) then w.admin_code end
               from workspaces w where w.id = p_workspace;
end $function$
;
