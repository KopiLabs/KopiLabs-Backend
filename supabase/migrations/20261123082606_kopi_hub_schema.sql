-- Kopi Hub — CRM for tuition centres (multi-centre).
create extension if not exists pgcrypto;

create table public.centres (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  short_name    text,
  address       text default '',
  phone         text default '',
  hours         text default '',
  timezone      text not null default 'Asia/Singapore',
  tutor_code    text not null default upper(substr(md5(random()::text), 1, 8)),
  admin_code    text not null default upper(substr(md5(random()::text), 1, 8)),
  settings      jsonb not null default '{}'::jsonb,
  created_at    timestamptz not null default now()
);

create table public.centre_members (
  centre_id  uuid not null references public.centres(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  role       text not null default 'staff' check (role in ('owner','staff')),
  created_at timestamptz not null default now(),
  primary key (centre_id, user_id)
);

create table public.subjects (
  id         uuid primary key default gen_random_uuid(),
  centre_id  uuid not null references public.centres(id) on delete cascade,
  code       text not null,
  name       text not null,
  sort       int not null default 0,
  unique (centre_id, code)
);

create table public.tutors (
  id         uuid primary key default gen_random_uuid(),
  centre_id  uuid not null references public.centres(id) on delete cascade,
  name       text not null,
  phone      text default '',
  email      text default '',
  subjects   text[] not null default '{}',
  levels     text[] not null default '{}',
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.contacts (
  id         uuid primary key default gen_random_uuid(),
  centre_id  uuid not null references public.centres(id) on delete cascade,
  kind       text not null check (kind in ('parent','student')),
  name       text not null,
  phone      text default '',
  email      text default '',
  parent_id  uuid references public.contacts(id) on delete set null,
  level      text default '',
  school     text default '',
  status     text not null default 'active' check (status in ('active','paused','left')),
  tags       text[] not null default '{}',
  notes      text default '',
  custom     jsonb not null default '{}'::jsonb,
  channel    text,
  chat_id    text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index contacts_chat_uidx on public.contacts(centre_id, channel, chat_id) where chat_id is not null;
create index contacts_centre_idx on public.contacts(centre_id, kind);

create table public.leads (
  id             uuid primary key default gen_random_uuid(),
  centre_id      uuid not null references public.centres(id) on delete cascade,
  parent_name    text not null,
  student_name   text default '',
  phone          text default '',
  level          text default '',
  subject_code   text default '',
  preferred_time text default '',
  stage          text not null default 'new'
                 check (stage in ('new','contacted','trial_booked','enrolled','lost')),
  source         text not null default 'manual' check (source in ('bot','manual','walk_in','referral','website')),
  notes          text default '',
  custom         jsonb not null default '{}'::jsonb,
  position       double precision not null default 0,
  contact_id     uuid references public.contacts(id) on delete set null,
  bot_key        text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index leads_centre_stage_idx on public.leads(centre_id, stage);

create table public.slots (
  id           uuid primary key default gen_random_uuid(),
  centre_id    uuid not null references public.centres(id) on delete cascade,
  tutor_id     uuid not null references public.tutors(id) on delete cascade,
  subject_code text not null,
  start_at     timestamptz not null,
  duration_min int not null default 60,
  status       text not null default 'open' check (status in ('open','booked','removed')),
  created_at   timestamptz not null default now()
);
create index slots_centre_start_idx on public.slots(centre_id, start_at);

create table public.bookings (
  id                 uuid primary key default gen_random_uuid(),
  centre_id          uuid not null references public.centres(id) on delete cascade,
  slot_id            uuid not null references public.slots(id) on delete cascade,
  student_contact_id uuid references public.contacts(id) on delete set null,
  parent_contact_id  uuid references public.contacts(id) on delete set null,
  bot_key            text,
  student_name       text not null,
  level              text not null default '',
  mode               text not null default 'centre' check (mode in ('centre','online')),
  status             text not null default 'confirmed'
                     check (status in ('confirmed','cancelled','attended','no_show')),
  reminded           int[] not null default '{}',
  source             text not null default 'crm' check (source in ('bot','crm')),
  created_at         timestamptz not null default now()
);
create index bookings_centre_idx on public.bookings(centre_id, status);
create unique index bookings_one_live_per_slot on public.bookings(slot_id) where status in ('confirmed','attended','no_show');

create table public.custom_fields (
  id        uuid primary key default gen_random_uuid(),
  centre_id uuid not null references public.centres(id) on delete cascade,
  entity    text not null check (entity in ('contact','lead')),
  key       text not null,
  label     text not null,
  type      text not null default 'text' check (type in ('text','number','date','select','checkbox')),
  options   text[] not null default '{}',
  sort      int not null default 0,
  unique (centre_id, entity, key)
);

create table public.faq (
  id        uuid primary key default gen_random_uuid(),
  centre_id uuid not null references public.centres(id) on delete cascade,
  title     text not null,
  keywords  text[] not null default '{}',
  answer    text not null,
  sort      int not null default 0
);

create table public.activity (
  id         uuid primary key default gen_random_uuid(),
  centre_id  uuid not null references public.centres(id) on delete cascade,
  contact_id uuid references public.contacts(id) on delete cascade,
  lead_id    uuid references public.leads(id) on delete cascade,
  kind       text not null default 'note',
  body       text not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index activity_contact_idx on public.activity(contact_id, created_at desc);
create index activity_lead_idx on public.activity(lead_id, created_at desc);

create table public.bot_sessions (
  centre_id  uuid not null references public.centres(id) on delete cascade,
  key        text not null,
  channel    text not null,
  chat_id    text not null,
  name       text,
  phone      text,
  student    text,
  role       text not null default 'parent' check (role in ('parent','tutor','admin')),
  tutor_id   uuid references public.tutors(id) on delete set null,
  contact_id uuid references public.contacts(id) on delete set null,
  state      text,
  state_data jsonb not null default '{}'::jsonb,
  buttons    jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  primary key (centre_id, key)
);

create table public.bot_kv (
  centre_id uuid not null references public.centres(id) on delete cascade,
  k text not null,
  v text,
  primary key (centre_id, k)
);

create or replace function public.touch_updated_at() returns trigger language plpgsql set search_path = public as $$
begin new.updated_at = now(); return new; end $$;
create trigger contacts_touch before update on public.contacts for each row execute function public.touch_updated_at();
create trigger leads_touch    before update on public.leads    for each row execute function public.touch_updated_at();

create or replace function public.is_member(c uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.centre_members m where m.centre_id = c and m.user_id = auth.uid())
$$;

create or replace function public.is_owner(c uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.centre_members m where m.centre_id = c and m.user_id = auth.uid() and m.role = 'owner')
$$;

alter table public.centres        enable row level security;
alter table public.centre_members enable row level security;
alter table public.subjects       enable row level security;
alter table public.tutors         enable row level security;
alter table public.contacts       enable row level security;
alter table public.leads          enable row level security;
alter table public.slots          enable row level security;
alter table public.bookings       enable row level security;
alter table public.custom_fields  enable row level security;
alter table public.faq            enable row level security;
alter table public.activity       enable row level security;
alter table public.bot_sessions   enable row level security;
alter table public.bot_kv         enable row level security;

create policy centres_read   on public.centres for select using (public.is_member(id));
create policy centres_update on public.centres for update using (public.is_member(id)) with check (public.is_member(id));

create policy members_read   on public.centre_members for select using (public.is_member(centre_id));
create policy members_delete on public.centre_members for delete using (public.is_owner(centre_id) and user_id <> auth.uid());

do $$
declare t text;
begin
  foreach t in array array['subjects','tutors','contacts','leads','slots','bookings','custom_fields','faq','activity'] loop
    execute format('create policy %1$s_all on public.%1$s for all using (public.is_member(centre_id)) with check (public.is_member(centre_id))', t);
  end loop;
end $$;

create policy bot_sessions_read on public.bot_sessions for select using (public.is_member(centre_id));

create or replace function public.create_centre(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  insert into centres(name, short_name, settings) values (p_name, p_name, jsonb_build_object(
    'levels', jsonb_build_array('P1-P3','P4-P6','Sec 1-2','Sec 3-4','JC'),
    'slot_times', jsonb_build_array('09:00','10:30','13:00','14:30','16:00','17:30','19:00','20:30'),
    'durations_min', jsonb_build_array(60,90,120),
    'days_ahead', 14, 'cancel_cutoff_hours', 24,
    'reminders_hours', jsonb_build_array(24,2), 'daily_summary_time', '08:00',
    'trial_times', jsonb_build_array('Weekday afternoon','Weekday evening','Saturday','Sunday'),
    'ai_enabled', false))
  returning id into c;
  insert into centre_members(centre_id, user_id, role) values (c, auth.uid(), 'owner');
  insert into subjects(centre_id, code, name, sort) values
    (c,'math','Mathematics',1),(c,'eng','English',2),(c,'sci','Science',3),(c,'chi','Chinese',4);
  insert into faq(centre_id, title, keywords, answer, sort) values
    (c,'💰 Fees', array['fee','fees','price','cost','how much'], 'Please ask us about fees for your child''s level.', 1),
    (c,'📍 Location & hours', array['where','location','address','hours','open'], 'Edit this answer in Kopi Hub → Settings → FAQ.', 2);
  return c;
end $$;

create or replace function public.add_member(p_centre uuid, p_email text) returns text
language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  if not public.is_owner(p_centre) then raise exception 'Only the owner can add staff'; end if;
  select id into u from auth.users where lower(email) = lower(trim(p_email));
  if u is null then return 'not_found'; end if;
  insert into centre_members(centre_id, user_id, role) values (p_centre, u, 'staff') on conflict do nothing;
  return 'added';
end $$;

create or replace function public.centre_team(p_centre uuid)
returns table(user_id uuid, email text, role text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select m.user_id, u.email::text, m.role, m.created_at
  from centre_members m join auth.users u on u.id = m.user_id
  where m.centre_id = p_centre and public.is_member(p_centre)
  order by m.created_at
$$;

create or replace function public.book_slot(
  p_slot uuid, p_student_name text, p_level text, p_mode text,
  p_student_contact uuid default null, p_parent_contact uuid default null,
  p_bot_key text default null, p_source text default 'crm'
) returns uuid
language plpgsql security invoker set search_path = public as $$
declare s slots; b uuid;
begin
  update slots set status = 'booked' where id = p_slot and status = 'open' returning * into s;
  if s.id is null then return null; end if;
  insert into bookings(centre_id, slot_id, student_contact_id, parent_contact_id, bot_key,
                       student_name, level, mode, source)
  values (s.centre_id, s.id, p_student_contact, p_parent_contact, p_bot_key,
          p_student_name, coalesce(p_level,''), coalesce(p_mode,'centre'), p_source)
  returning id into b;
  return b;
end $$;

create or replace function public.cancel_booking(p_booking uuid, p_reopen boolean default true) returns void
language plpgsql security invoker set search_path = public as $$
declare sid uuid;
begin
  update bookings set status = 'cancelled' where id = p_booking and status = 'confirmed' returning slot_id into sid;
  if sid is not null then
    update slots set status = case when p_reopen then 'open' else 'removed' end where id = sid;
  end if;
end $$;

grant execute on function public.create_centre(text) to authenticated;
grant execute on function public.add_member(uuid, text) to authenticated;
grant execute on function public.centre_team(uuid) to authenticated;
grant execute on function public.book_slot(uuid, text, text, text, uuid, uuid, text, text) to authenticated, service_role;
grant execute on function public.cancel_booking(uuid, boolean) to authenticated, service_role;

revoke execute on function public.create_centre(text), public.add_member(uuid, text), public.centre_team(uuid),
  public.book_slot(uuid, text, text, text, uuid, uuid, text, text), public.cancel_booking(uuid, boolean),
  public.is_member(uuid), public.is_owner(uuid) from public, anon;
grant execute on function public.is_member(uuid), public.is_owner(uuid) to authenticated, service_role;
