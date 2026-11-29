-- "Get reminders on Telegram" after a web booking. web_book now also returns a one-time claim code; the page shows it as a
-- t.me link (?start=claim_<CODE>). Opening it in Telegram hands THAT ONE booking to the chat, so the parent gets reminders and
-- can use "my lessons", cancel and move. Because the booker alone sees the code, it proves who they are without a login.
-- Guardrails (see the risk review of 2026-11-30): single use; dies at the earlier of 24h or the lesson start; only a hash is
-- stored; it moves only the claimed booking (no account merge, no phone or email copied); the bot shows the child's first
-- name only so the real parent notices if a stranger claimed first; 5 wrong tries lock the chat for 15 minutes; a business's
-- own bot cannot claim another business's booking.
-- shortcut: if a stranger gets the link first they win; only the short expiry limits it (an SMS code would be stronger).

create table public.booking_claims (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  booking_id   uuid not null references public.bookings(id) on delete cascade,
  code_hash    text not null unique,
  created_at   timestamptz not null default now(),
  expires_at   timestamptz not null,
  used_at      timestamptz,
  used_by_chat text
);
create index booking_claims_workspace_idx on public.booking_claims(workspace_id);
create index booking_claims_booking_idx on public.booking_claims(booking_id);
alter table public.booking_claims enable row level security;      -- no policies: service role only
revoke all on public.booking_claims from anon, authenticated;
grant all on public.booking_claims to service_role;

-- web_book: same as before, plus claim_code (shown once; never stored in plain text).
drop function public.web_book(uuid, uuid, timestamptz, uuid, text, text, text, text, text, text, boolean);
create function public.web_book(p_workspace uuid, p_service uuid, p_start timestamptz, p_provider uuid,
                                p_parent_name text, p_phone text, p_email text, p_student_name text,
                                p_level text default '', p_mode text default 'centre', p_consent boolean default false)
returns table(booking_id uuid, provider_id uuid, provider_name text, claim_code text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare s services; tz text; d date; prov uuid; pk text := public.phone_key(p_phone);
        parent uuid; stu uuid; b uuid; code text;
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

  delete from booking_claims where created_at < now() - interval '30 days';
  code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 20));
  insert into booking_claims(workspace_id, booking_id, code_hash, expires_at)
  values (p_workspace, b, encode(sha256(convert_to(code, 'UTF8')), 'hex'), least(now() + interval '24 hours', p_start));
  return query select b, prov, (select pr.name from providers pr where pr.id = prov), code;
end $$;

-- The bot side. Empty result = wrong, used, expired, cancelled or foreign code (say "this link no longer works; ask the centre").
create function public.bot_claim_booking(p_channel uuid, p_chat_id text, p_code text)
returns table(workspace_id uuid, workspace_name text, booking_id uuid, contact_id uuid, student_first_name text,
              service_name text, provider_name text, start_at timestamptz)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare cl booking_claims; b bookings; ch channels; code text := upper(trim(coalesce(p_code, ''))); pc uuid; stu uuid;
begin
  delete from code_attempts where tried_at < now() - interval '1 day';
  if (select count(*) from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id
        and a.tried_at > now() - interval '15 minutes') >= 5
    then raise exception 'Too many attempts, try again later'; end if;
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
end $$;

revoke execute on function public.web_book(uuid, uuid, timestamptz, uuid, text, text, text, text, text, text, boolean),
  public.bot_claim_booking(uuid, text, text) from public, anon, authenticated;
grant execute on function public.web_book(uuid, uuid, timestamptz, uuid, text, text, text, text, text, text, boolean),
  public.bot_claim_booking(uuid, text, text) to service_role;
