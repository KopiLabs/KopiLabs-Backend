-- Phase 0 week 1: generic data model (blueprint p.11-12).
-- centres -> workspaces, tutors -> providers, staff -> admin/provider roles,
-- plus services and provider availability. Nothing reads the old names yet
-- (the bot still uses SQLite), so this is a safe rename.

-- 1. Renames ---------------------------------------------------------------
alter table public.centres        rename to workspaces;
alter table public.centre_members rename to members;
alter table public.tutors         rename to providers;

do $$
declare r record;
begin
  for r in select table_name from information_schema.columns
           where table_schema = 'public' and column_name = 'centre_id' loop
    execute format('alter table public.%I rename column centre_id to workspace_id', r.table_name);
  end loop;
end $$;
alter table public.slots        rename column tutor_id to provider_id;
alter table public.bot_sessions rename column tutor_id to provider_id;

-- 2. Workspace fields ------------------------------------------------------
alter table public.workspaces
  add column type     text  not null default 'business' check (type in ('business','solo')),
  add column template text  not null default 'tuition'  check (template in ('tuition','salon','clinic')),
  add column plan     text  not null default 'starter'  check (plan in ('starter','growth','pro')),
  add column labels   jsonb not null default '{"provider":"Tutor","contact":"Student","booking":"Lesson"}',
  add column branding jsonb not null default '{}';

-- 3. Roles: owner / admin / provider (old 'staff' becomes 'admin') ----------
alter table public.members drop constraint centre_members_role_check;
update public.members set role = 'admin' where role = 'staff';
alter table public.members alter column role set default 'provider';
alter table public.members add constraint members_role_check check (role in ('owner','admin','provider'));

-- 4. Providers can be linked to a login -------------------------------------
alter table public.providers add column user_id uuid references auth.users(id) on delete set null;
create unique index providers_user_uidx on public.providers(workspace_id, user_id) where user_id is not null;

-- 5. Services, availability, richer bookings --------------------------------
create table public.services (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name         text not null,
  duration_min int  not null check (duration_min > 0),
  price_cents  int  not null default 0 check (price_cents >= 0),
  buffer_min   int  not null default 0 check (buffer_min >= 0),
  capacity     int  not null default 1 check (capacity >= 1),   -- 1 = one-to-one, >1 = group class
  mode         text not null default 'in_person' check (mode in ('in_person','online','both')),
  active       boolean not null default true,
  created_at   timestamptz not null default now()
);

create table public.provider_services (
  provider_id uuid not null references public.providers(id) on delete cascade,
  service_id  uuid not null references public.services(id)  on delete cascade,
  primary key (provider_id, service_id)
);

-- Weekly hours: weekday 0 = Sunday .. 6 = Saturday, local time of the workspace.
create table public.availability_rules (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  provider_id  uuid not null references public.providers(id)  on delete cascade,
  weekday      int  not null check (weekday between 0 and 6),
  start_time   time not null,
  end_time     time not null,
  check (end_time > start_time)
);
create index availability_rules_provider_idx on public.availability_rules(provider_id, weekday);

-- One-off changes: kind 'off' blocks the day (or the time range), 'extra' adds hours.
create table public.availability_exceptions (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  provider_id  uuid not null references public.providers(id)  on delete cascade,
  day          date not null,
  kind         text not null check (kind in ('off','extra')),
  start_time   time,
  end_time     time,
  check ((start_time is null) = (end_time is null)),
  check (kind = 'off' or start_time is not null)
);
create index availability_exceptions_provider_idx on public.availability_exceptions(provider_id, day);

-- Bookings point at service + provider + time; the old slot link stays optional
-- until the bot moves onto the new engine (week 3).
alter table public.bookings
  alter column slot_id drop not null,
  add column service_id  uuid references public.services(id)  on delete set null,
  add column provider_id uuid references public.providers(id) on delete set null,
  add column start_at    timestamptz,
  add column end_at      timestamptz;
create index bookings_provider_time_idx on public.bookings(provider_id, start_at);

-- 6. Access helpers (recreated: SQL function bodies kept the old table names) -
create or replace function public.is_member(c uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members m where m.workspace_id = c and m.user_id = auth.uid())
$$;

create or replace function public.is_owner(c uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members m where m.workspace_id = c and m.user_id = auth.uid() and m.role = 'owner')
$$;

-- Owner or admin (front desk): everything except settings/billing, which stay owner-only.
create or replace function public.is_staff(w uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members m where m.workspace_id = w and m.user_id = auth.uid() and m.role in ('owner','admin'))
$$;

create or replace function public.is_own_provider(p uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.providers x where x.id = p and x.user_id = auth.uid())
$$;

-- 7. Policies ---------------------------------------------------------------
-- Leads: owner/admin only (blueprint p.3). Providers have no pipeline access.
drop policy leads_all on public.leads;
create policy leads_staff on public.leads for all
  using (public.is_staff(workspace_id)) with check (public.is_staff(workspace_id));

-- Only the owner changes workspace settings; members delete rule keeps working.
drop policy centres_update on public.workspaces;
create policy workspaces_update on public.workspaces for update
  using (public.is_owner(id)) with check (public.is_owner(id));

alter table public.services                 enable row level security;
alter table public.provider_services        enable row level security;
alter table public.availability_rules       enable row level security;
alter table public.availability_exceptions  enable row level security;

create policy services_read  on public.services for select using (public.is_member(workspace_id));
create policy services_write on public.services for all
  using (public.is_staff(workspace_id)) with check (public.is_staff(workspace_id));

create policy provider_services_read on public.provider_services for select
  using (exists (select 1 from public.providers p where p.id = provider_id and public.is_member(p.workspace_id)));
create policy provider_services_write on public.provider_services for all
  using (exists (select 1 from public.providers p where p.id = provider_id and public.is_staff(p.workspace_id)))
  with check (exists (select 1 from public.providers p where p.id = provider_id and public.is_staff(p.workspace_id)));

-- A provider edits only their own hours; owner/admin edit anyone's.
do $$
declare t text;
begin
  foreach t in array array['availability_rules','availability_exceptions'] loop
    execute format('create policy %1$s_read on public.%1$s for select using (public.is_member(workspace_id))', t);
    execute format('create policy %1$s_write on public.%1$s for all
      using (public.is_staff(workspace_id) or public.is_own_provider(provider_id))
      with check (public.is_member(workspace_id) and (public.is_staff(workspace_id) or public.is_own_provider(provider_id)))', t);
  end loop;
end $$;

-- 8. Functions (renamed, same behaviour, new names) ---------------------------
drop function if exists public.load_demo_data(uuid);   -- dev-only; referenced the old names
drop function public.create_centre(text);
drop function public.add_member(uuid, text);
drop function public.centre_team(uuid);

create function public.create_workspace(p_name text, p_type text default 'business', p_template text default 'tuition')
returns uuid language plpgsql security definer set search_path = public as $$
declare w uuid;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  insert into workspaces(name, short_name, type, template, settings) values (p_name, p_name, p_type, p_template, jsonb_build_object(
    'levels', jsonb_build_array('P1-P3','P4-P6','Sec 1-2','Sec 3-4','JC'),
    'slot_times', jsonb_build_array('09:00','10:30','13:00','14:30','16:00','17:30','19:00','20:30'),
    'durations_min', jsonb_build_array(60,90,120),
    'days_ahead', 14, 'cancel_cutoff_hours', 24,
    'reminders_hours', jsonb_build_array(24,2), 'daily_summary_time', '08:00',
    'trial_times', jsonb_build_array('Weekday afternoon','Weekday evening','Saturday','Sunday'),
    'ai_enabled', false))
  returning id into w;
  insert into members(workspace_id, user_id, role) values (w, auth.uid(), 'owner');
  -- A solo provider is owner and provider of a one-person workspace.
  if p_type = 'solo' then
    insert into providers(workspace_id, name, user_id) values (w, p_name, auth.uid());
  end if;
  if p_template = 'tuition' then
    insert into subjects(workspace_id, code, name, sort) values
      (w,'math','Mathematics',1),(w,'eng','English',2),(w,'sci','Science',3),(w,'chi','Chinese',4);
  end if;
  insert into faq(workspace_id, title, keywords, answer, sort) values
    (w,'💰 Fees', array['fee','fees','price','cost','how much'], 'Please ask us about fees.', 1),
    (w,'📍 Location & hours', array['where','location','address','hours','open'], 'Edit this answer in Settings → FAQ.', 2);
  return w;
end $$;

-- Adds someone who already has a login. Email invites for new people come later.
create function public.add_member(p_workspace uuid, p_email text, p_role text default 'provider') returns text
language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  if not public.is_owner(p_workspace) then raise exception 'Only the owner can add team members'; end if;
  if p_role not in ('admin','provider') then raise exception 'Role must be admin or provider'; end if;
  select id into u from auth.users where lower(email) = lower(trim(p_email));
  if u is null then return 'not_found'; end if;
  insert into members(workspace_id, user_id, role) values (p_workspace, u, p_role) on conflict do nothing;
  return 'added';
end $$;

create function public.workspace_team(p_workspace uuid)
returns table(user_id uuid, email text, role text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select m.user_id, u.email::text, m.role, m.created_at
  from members m join auth.users u on u.id = m.user_id
  where m.workspace_id = p_workspace and public.is_staff(p_workspace)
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
  insert into bookings(workspace_id, slot_id, provider_id, start_at, end_at, student_contact_id, parent_contact_id,
                       bot_key, student_name, level, mode, source)
  values (s.workspace_id, s.id, s.provider_id, s.start_at, s.start_at + make_interval(mins => s.duration_min),
          p_student_contact, p_parent_contact, p_bot_key,
          p_student_name, coalesce(p_level,''), coalesce(p_mode,'centre'), p_source)
  returning id into b;
  return b;
end $$;

-- 9. Grants -----------------------------------------------------------------
grant select, insert, update, delete on
  public.services, public.provider_services, public.availability_rules, public.availability_exceptions
to authenticated;
grant all on all tables in schema public to service_role;
revoke all on all tables in schema public from anon;

revoke execute on function public.create_workspace(text, text, text), public.add_member(uuid, text, text),
  public.workspace_team(uuid), public.is_staff(uuid), public.is_own_provider(uuid) from public, anon;
grant execute on function public.create_workspace(text, text, text), public.add_member(uuid, text, text),
  public.workspace_team(uuid) to authenticated;
grant execute on function public.is_staff(uuid), public.is_own_provider(uuid) to authenticated, service_role;
