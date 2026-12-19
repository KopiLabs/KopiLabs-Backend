-- Front desk role, and staff may edit the details of customers they serve.
--
-- members.role gains 'front_desk': sees and edits every customer, makes, moves and cancels any booking, adds notes
-- and reads the waiting "talk to staff" threads. Not settings, team, services, leads or deletes (those stay with the
-- owner and admin through is_staff, which is unchanged). A provider (staff) may now also UPDATE the customers they
-- already can read (name, phone, email, notes, tags), but never the chat link columns.
--
-- The bot is not affected: it uses the service role, and its staff roles live in chat_links, not members.
-- Known gap: bookings changed by a front desk login are labelled 'provider' in changed_by, like any non-owner/admin.

alter table public.members drop constraint members_role_check;
alter table public.members add constraint members_role_check check (role in ('owner','admin','front_desk','provider'));

-- Owner, admin or front desk: the people who run customers and bookings day to day.
create function public.can_serve(w uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members m where m.workspace_id = w and m.user_id = auth.uid()
                 and m.role in ('owner','admin','front_desk'))
$$;
revoke execute on function public.can_serve(uuid) from public, anon;
grant execute on function public.can_serve(uuid) to authenticated, service_role;

-- Same signature as before, so create or replace is safe: front_desk is now a role the owner or admin can add.
create or replace function public.add_member(p_workspace uuid, p_email text, p_role text default 'provider') returns text
language plpgsql security definer set search_path = public as $$
declare u uuid; w workspaces;
begin
  if not public.is_staff(p_workspace) then raise exception 'Only the owner or admin can add team members'; end if;
  if p_role not in ('admin','front_desk','provider') then raise exception 'Role must be admin, front_desk or provider'; end if;
  if p_role = 'admin' and not public.is_owner(p_workspace) then raise exception 'Only the owner can add an admin'; end if;
  select * into w from workspaces where id = p_workspace;
  if w.type = 'solo' then raise exception 'A solo workspace has no team'; end if;
  select id into u from auth.users where lower(email) = lower(trim(p_email));
  if u is null then return 'not_found'; end if;
  insert into members(workspace_id, user_id, role) values (p_workspace, u, p_role) on conflict do nothing;
  return 'added';
end $$;

-- Front desk: customers (no delete), bookings (no delete), notes, messages and waiting threads.
create policy contacts_fd_select on public.contacts for select using (public.can_serve(workspace_id));
create policy contacts_fd_insert on public.contacts for insert with check (public.can_serve(workspace_id));
create policy contacts_fd_update on public.contacts for update
  using (public.can_serve(workspace_id)) with check (public.can_serve(workspace_id));

create policy bookings_fd_select on public.bookings for select using (public.can_serve(workspace_id));
create policy bookings_fd_insert on public.bookings for insert with check (public.can_serve(workspace_id));
create policy bookings_fd_update on public.bookings for update
  using (public.can_serve(workspace_id)) with check (public.can_serve(workspace_id));

create policy activity_fd_select on public.activity for select using (public.can_serve(workspace_id));
create policy activity_fd_insert on public.activity for insert with check (public.can_serve(workspace_id)
  and (contact_id is null or exists (select 1 from public.contacts c where c.id = activity.contact_id and c.workspace_id = activity.workspace_id)));

create policy messages_fd_select on public.messages for select using (public.can_serve(workspace_id));
create policy messages_fd_insert on public.messages for insert with check (public.can_serve(workspace_id)
  and exists (select 1 from public.contacts c where c.id = messages.contact_id and c.workspace_id = messages.workspace_id));

create policy staff_threads_fd_read on public.staff_threads for select to authenticated using (public.can_serve(workspace_id));

-- Staff (providers) may edit the customers they already can read, nothing else.
create policy contacts_provider_update on public.contacts for update using (
  exists (select 1 from public.bookings b
          where b.workspace_id = contacts.workspace_id
            and public.is_own_provider(b.provider_id)
            and contacts.id in (b.student_contact_id, b.parent_contact_id)))
  with check (
  exists (select 1 from public.bookings b
          where b.workspace_id = contacts.workspace_id
            and public.is_own_provider(b.provider_id)
            and contacts.id in (b.student_contact_id, b.parent_contact_id)));

-- Only the owner, admin or the bot may move a customer between chats or kinds: front desk and staff edit details only.
create function public.contacts_guard_links() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.is_staff(old.workspace_id)
     and (new.workspace_id is distinct from old.workspace_id or new.kind is distinct from old.kind
          or new.chat_id is distinct from old.chat_id or new.channel is distinct from old.channel
          or new.parent_id is distinct from old.parent_id) then
    raise exception 'Only the owner or admin can change a customer''s chat link' using hint = 'not_allowed';
  end if;
  return new;
end $$;
create trigger contacts_guard_links before update on public.contacts
  for each row execute function public.contacts_guard_links();
