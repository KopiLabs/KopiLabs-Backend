-- Personal staff invites (decision 2026-11-29, "A+"): an admin chat creates a single-use, 48-hour invite for ONE specific
-- tutor; the tutor opens t.me/<bot>?start=join_<CODE>, becomes staff already linked to their own provider profile (no picking
-- a name, no shared secret). Admins can list staff chats and remove one person. Only a hash of the code is stored.
-- The shared /tutor and /admin codes (unlock_role) keep working as a fallback.
-- shortcut: only tutor invites can be created from the bot; admins join with the admin code or, later, from the web app.

create table public.staff_invites (
  id              uuid primary key default gen_random_uuid(),
  workspace_id    uuid not null references public.workspaces(id) on delete cascade,
  code_hash       text not null unique,
  role            text not null default 'tutor' check (role in ('tutor','admin')),
  provider_id     uuid references public.providers(id) on delete cascade,
  created_by_chat text,
  created_at      timestamptz not null default now(),
  expires_at      timestamptz not null default now() + interval '48 hours',
  used_at         timestamptz,
  used_by_chat    text,
  check (role <> 'tutor' or provider_id is not null)
);
create index staff_invites_workspace_idx on public.staff_invites(workspace_id);
create index staff_invites_provider_idx on public.staff_invites(provider_id);
alter table public.staff_invites enable row level security;     -- no policies: service role only
revoke all on public.staff_invites from anon, authenticated;
grant all on public.staff_invites to service_role;

-- Returns the code (16 characters, shown once; the bot builds the link). A new invite for the same tutor replaces the old unused one.
create function public.bot_create_staff_invite(p_channel uuid, p_chat_id text, p_workspace uuid,
                                               p_role text default 'tutor', p_provider uuid default null)
returns text language plpgsql security definer set search_path = public as $$
declare code text;
begin
  if not exists (select 1 from chat_links where channel_id = p_channel and chat_id = p_chat_id
                   and workspace_id = p_workspace and role = 'admin')
    then raise exception 'Only an admin chat can invite staff'; end if;
  if p_role <> 'tutor' then raise exception 'Only tutor invites can be created here'; end if;
  if not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace and active)
    then raise exception 'Unknown provider'; end if;
  delete from staff_invites where created_at < now() - interval '30 days';
  delete from staff_invites where workspace_id = p_workspace and provider_id = p_provider and used_at is null;
  if (select count(*) from staff_invites where workspace_id = p_workspace and used_at is null and expires_at > now()) >= 50
    then raise exception 'Too many open invites'; end if;
  code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  insert into staff_invites(workspace_id, code_hash, role, provider_id, created_by_chat)
  values (p_workspace, encode(sha256(convert_to(code, 'UTF8')), 'hex'), 'tutor', p_provider, p_chat_id);
  return code;
end $$;

-- The person who opened the link. Empty result = wrong, used or expired code. Same lockout as unlock_role (5 tries / 15 min).
create function public.bot_use_staff_invite(p_channel uuid, p_chat_id text, p_code text)
returns table(workspace_id uuid, role text, provider_id uuid, provider_name text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare inv staff_invites; code text := upper(trim(coalesce(p_code, ''))); pname text;
begin
  delete from code_attempts where tried_at < now() - interval '1 day';
  if (select count(*) from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id
        and a.tried_at > now() - interval '15 minutes') >= 5
    then raise exception 'Too many attempts, try again later'; end if;

  select * into inv from staff_invites i
   where i.code_hash = encode(sha256(convert_to(code, 'UTF8')), 'hex') and i.used_at is null and i.expires_at > now();
  if inv.id is null or code = '' then
    insert into code_attempts(channel_id, chat_id) values (p_channel, p_chat_id);
    return;
  end if;
  if exists (select 1 from chat_links cl where cl.channel_id = p_channel and cl.chat_id = p_chat_id
               and cl.workspace_id = inv.workspace_id and cl.role = 'admin')
    then raise exception 'This chat is already an admin chat'; end if;

  update staff_invites set used_at = now(), used_by_chat = p_chat_id where id = inv.id;
  delete from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id;
  perform public._link_chat(p_channel, p_chat_id, inv.workspace_id, inv.role);
  update chat_links set provider_id = inv.provider_id
   where channel_id = p_channel and chat_id = p_chat_id and workspace_id = inv.workspace_id;
  select p.name into pname from providers p where p.id = inv.provider_id;
  return query select inv.workspace_id, inv.role, inv.provider_id, pname;
end $$;

create function public.bot_list_staff_chats(p_workspace uuid)
returns table(channel_id uuid, chat_id text, role text, provider_id uuid, provider_name text, last_used_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select cl.channel_id, cl.chat_id, cl.role, cl.provider_id, p.name, cl.last_used_at
               from chat_links cl left join providers p on p.id = cl.provider_id
               where cl.workspace_id = p_workspace and cl.role in ('tutor', 'admin')
               order by cl.role, p.name nulls last, cl.last_used_at desc;
end $$;

-- One person loses staff access (their chat becomes a normal parent chat). An admin cannot remove themselves.
create function public.bot_revoke_staff_chat(p_workspace uuid, p_by_channel uuid, p_by_chat text,
                                             p_target_channel uuid, p_target_chat text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from chat_links where channel_id = p_by_channel and chat_id = p_by_chat
                   and workspace_id = p_workspace and role = 'admin')
    then raise exception 'Only an admin chat can remove staff'; end if;
  if p_by_channel = p_target_channel and p_by_chat = p_target_chat then raise exception 'You cannot remove yourself'; end if;
  update chat_links set role = 'parent', provider_id = null
   where channel_id = p_target_channel and chat_id = p_target_chat and workspace_id = p_workspace and role in ('tutor', 'admin');
  return found;
end $$;

-- Rotating the codes also cancels invites that nobody has used yet.
create or replace function public.rotate_workspace_codes(p_workspace uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner(p_workspace) then raise exception 'Only the owner can rotate codes'; end if;
  update workspaces
     set tutor_code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10)),
         admin_code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))
   where id = p_workspace;
  update chat_links set role = 'parent', provider_id = null
   where workspace_id = p_workspace and role in ('tutor', 'admin');
  delete from staff_invites where workspace_id = p_workspace and used_at is null;
end $$;

revoke execute on function public.bot_create_staff_invite(uuid, text, uuid, text, uuid), public.bot_use_staff_invite(uuid, text, text),
  public.bot_list_staff_chats(uuid), public.bot_revoke_staff_chat(uuid, uuid, text, uuid, text) from public, anon, authenticated;
grant execute on function public.bot_create_staff_invite(uuid, text, uuid, text, uuid), public.bot_use_staff_invite(uuid, text, text),
  public.bot_list_staff_chats(uuid), public.bot_revoke_staff_chat(uuid, uuid, text, uuid, text) to service_role;
