-- Hardening after the Supabase advisor + double-booking research (2026-11-27).

-- 1. Double-booking backstop: the database itself refuses overlapping live bookings for one provider,
--    whichever code path inserts (book_service, direct staff insert, bot with service role).
--    Group classes (capacity > 1) set exclusive = false so seats can share a start time.
create extension if not exists btree_gist with schema extensions;
alter table public.bookings add column exclusive boolean not null default true;
alter table public.bookings add constraint bookings_no_overlap exclude using gist (
  provider_id with =, tstzrange(start_at, end_at, '[)') with &&)
  where (exclusive and start_at is not null and status in ('confirmed','attended','no_show'));

-- book_service: same behaviour, plus exclusive flag and a clean null if the constraint ever fires.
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

-- reschedule_booking: same behaviour; if the constraint fires, put the booking back and say unavailable.
create or replace function public.reschedule_booking(p_booking uuid, p_new_start timestamptz, p_enforce_cutoff boolean default true)
returns text language plpgsql security definer set search_path = public as $$
declare b bookings; s services; tz text; d date; cutoff int;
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

  perform pg_advisory_xact_lock(hashtextextended(b.provider_id::text, 0));
  select * into s from services where id = b.service_id;
  select timezone into tz from workspaces where id = b.workspace_id;
  d := (p_new_start at time zone tz)::date;

  update bookings set status = 'cancelled' where id = b.id;
  if not exists (select 1 from public.bookable_times(b.service_id, d, d, b.provider_id) t where t.start_at = p_new_start) then
    update bookings set status = 'confirmed' where id = b.id;
    return 'unavailable';
  end if;
  begin
    update bookings
       set status = 'confirmed', start_at = p_new_start,
           end_at = p_new_start + make_interval(mins => s.duration_min), reminded = '{}'
     where id = b.id;
  exception when exclusion_violation then
    update bookings set status = 'confirmed' where id = b.id;
    return 'unavailable';
  end;
  return 'rescheduled';
end $$;

-- 2. Advisor: unindexed foreign keys (policies and joins filter on these).
create index if not exists activity_workspace_idx            on public.activity(workspace_id);
create index if not exists activity_created_by_idx           on public.activity(created_by);
create index if not exists availability_exceptions_ws_idx    on public.availability_exceptions(workspace_id);
create index if not exists availability_rules_ws_idx         on public.availability_rules(workspace_id);
create index if not exists bookings_parent_contact_idx       on public.bookings(parent_contact_id);
create index if not exists bookings_service_idx              on public.bookings(service_id);
create index if not exists bookings_student_contact_idx      on public.bookings(student_contact_id);
create index if not exists bot_sessions_contact_idx          on public.bot_sessions(contact_id);
create index if not exists bot_sessions_provider_idx         on public.bot_sessions(provider_id);
create index if not exists contacts_parent_idx               on public.contacts(parent_id);
create index if not exists faq_workspace_idx                 on public.faq(workspace_id);
create index if not exists leads_contact_idx                 on public.leads(contact_id);
create index if not exists members_user_idx                  on public.members(user_id);
create index if not exists provider_services_service_idx     on public.provider_services(service_id);
create index if not exists providers_user_idx                on public.providers(user_id);
create index if not exists services_workspace_idx            on public.services(workspace_id);
create index if not exists slots_provider_idx                on public.slots(provider_id);

-- 3. Advisor: auth.uid() re-evaluated per row.
drop policy members_delete on public.members;
create policy members_delete on public.members for delete
  using (public.is_owner(workspace_id) and user_id <> (select auth.uid()));
