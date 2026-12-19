-- Closed days: the whole business is shut on a date (public holiday, renovation). Owner/admin close and reopen days; everyone on the team reads them.
-- It reuses the existing mechanism the booking engine and the bot already follow: closing a day writes a one-day 'off' row in
-- availability_exceptions for every active tutor, tagged with closed_day_id so reopening removes exactly those rows (cascade).
-- No booking function is changed. Add-only: new table, one new nullable column, two new functions.
-- Known gaps: a tutor added after a day was closed is not shut that day; bookings already on a closed day are left as they are
-- (close_day returns how many, the dashboard warns, staff move or cancel them).

create table public.closed_days (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  day          date not null,
  reason       text check (reason is null or length(reason) <= 80),
  created_by   uuid default auth.uid() references auth.users(id) on delete set null,
  created_at   timestamptz not null default now(),
  unique (workspace_id, day)
);
alter table public.closed_days enable row level security;
revoke all on public.closed_days from public, anon, authenticated;
grant select on public.closed_days to authenticated;
grant all on public.closed_days to service_role;
create policy closed_days_read on public.closed_days for select using (public.is_member(workspace_id));
create trigger closed_days_audit after insert or update or delete on public.closed_days for each row execute function public._audit();

alter table public.availability_exceptions add column closed_day_id uuid references public.closed_days(id) on delete cascade;
create index availability_exceptions_closed_idx on public.availability_exceptions(closed_day_id) where closed_day_id is not null;

-- Returns how many bookings are already on that day, so the screen can warn.
create function public.close_day(p_workspace uuid, p_day date, p_reason text default null) returns int
language plpgsql security definer set search_path = public as $$
declare tz text; cid uuid; n int;
begin
  if not public.is_staff(p_workspace) then raise exception 'Only the owner or admin can close a day' using hint = 'not_allowed'; end if;
  select timezone into tz from workspaces where id = p_workspace;
  if p_day is null or p_day < (now() at time zone coalesce(tz, 'Asia/Singapore'))::date then raise exception 'Pick today or a later day' using hint = 'past'; end if;
  if p_day > (now() at time zone coalesce(tz, 'Asia/Singapore'))::date + 730 then raise exception 'That is too far ahead' using hint = 'too_far'; end if;
  if exists (select 1 from closed_days where workspace_id = p_workspace and day = p_day) then raise exception 'That day is already closed' using hint = 'already'; end if;
  if (select count(*) from closed_days where workspace_id = p_workspace and day >= (now() at time zone coalesce(tz, 'Asia/Singapore'))::date) >= 200 then
    raise exception 'Too many closed days ahead' using hint = 'too_many';
  end if;
  insert into closed_days(workspace_id, day, reason) values (p_workspace, p_day, nullif(trim(coalesce(p_reason, '')), '')) returning id into cid;
  insert into availability_exceptions(workspace_id, provider_id, day, kind, closed_day_id)
  select p_workspace, p.id, p_day, 'off', cid from providers p
   where p.workspace_id = p_workspace and p.active;      -- also for someone already on leave: removing that leave must not open a closed day
  select count(*) into n from bookings b
   where b.workspace_id = p_workspace and b.status = 'confirmed' and (b.start_at at time zone coalesce(tz, 'Asia/Singapore'))::date = p_day;
  return n;
end $$;

create function public.reopen_day(p_workspace uuid, p_day date) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff(p_workspace) then raise exception 'Only the owner or admin can reopen a day' using hint = 'not_allowed'; end if;
  delete from closed_days where workspace_id = p_workspace and day = p_day;      -- the tagged 'off' rows go with it
  return 'reopened';
end $$;

-- A closed day's rows go only when the day is reopened (or the tutor or business is deleted). Without this, "remove my leave" from the
-- bot, which deletes every exception a tutor has that date, would open that tutor on a closed day. Such a delete now skips these rows.
create function public._keep_closed_day_off() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.closed_day_id is not null
     and exists (select 1 from closed_days where id = old.closed_day_id)
     and exists (select 1 from providers where id = old.provider_id)
     and exists (select 1 from workspaces where id = old.workspace_id) then
    return null;
  end if;
  return old;
end $$;
revoke execute on function public._keep_closed_day_off() from public, anon, authenticated;
create trigger availability_exceptions_keep_closed before delete on public.availability_exceptions
  for each row execute function public._keep_closed_day_off();

revoke execute on function public.close_day(uuid, date, text), public.reopen_day(uuid, date) from public, anon;
grant execute on function public.close_day(uuid, date, text), public.reopen_day(uuid, date) to authenticated, service_role;
