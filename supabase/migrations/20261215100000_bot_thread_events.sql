-- thread_events: what happened in "talk to staff", one row per event, so there is a history of each parent's
-- handoffs on this side (staff_threads keeps only the latest). For the Inbox later; the bot writes it now.
-- Ids, a short code and a time only: never message text, names or phones.
--   event: handed_off     the parent was handed to staff (reason = why)
--          no_staff       not handed off: the business has no admin chat (reason = why it was asked)
--          send_failed    handed off, but no admin could be alerted, so it was closed again
--          stuck          found handed off with no alert on record, so it was closed again
--          resumed        an admin chat resumed the bot (staff_chat = which)
--          parent_ended   the parent tapped "I don't need help"
--   reason: the bot's code for why (button, data_request, unmatched, regular_lessons), or null
create table public.thread_events (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  contact_id   uuid not null references public.contacts(id) on delete cascade,
  event        text not null check (event in ('handed_off','no_staff','send_failed','stuck','resumed','parent_ended')),
  reason       text check (reason is null or char_length(reason) <= 50),
  staff_chat   text check (staff_chat is null or char_length(staff_chat) <= 64),
  created_at   timestamptz not null default now()
);
create index thread_events_contact on public.thread_events(workspace_id, contact_id, created_at);
alter table public.thread_events enable row level security;
revoke all on public.thread_events from anon, authenticated;
grant all on public.thread_events to service_role;

-- Records one event; returns its id. Errors: Unknown contact (not a parent of this business), Unknown event,
-- Reason too long (over 50 characters), Staff chat only for resumed.
create function public.bot_log_thread_event(p_workspace uuid, p_contact uuid, p_event text,
                                            p_reason text default null, p_staff_chat text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not exists (select 1 from contacts where id = p_contact and workspace_id = p_workspace and kind = 'parent')
    then raise exception 'Unknown contact'; end if;
  if p_event is null or p_event not in ('handed_off','no_staff','send_failed','stuck','resumed','parent_ended')
    then raise exception 'Unknown event'; end if;
  if char_length(p_reason) > 50 then raise exception 'Reason too long'; end if;
  if p_staff_chat is not null and p_event <> 'resumed' then raise exception 'Staff chat only for resumed'; end if;
  insert into thread_events(workspace_id, contact_id, event, reason, staff_chat)
  values (p_workspace, p_contact, p_event, nullif(p_reason, ''), p_staff_chat)
  returning id into v_id;
  return v_id;
end $$;

revoke execute on function public.bot_log_thread_event(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.bot_log_thread_event(uuid, uuid, text, text, text) to service_role;
