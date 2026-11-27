-- Channels (blueprint p.11, p.13): each business connects its own Telegram / WhatsApp / Instagram.
-- The bot resolves the workspace FROM the channel, so it never trusts a workspace id it was handed
-- (it runs on the service role, which bypasses RLS). Tokens live in Supabase Vault, never in a column,
-- and are only readable by the service role.
-- shortcut: no 'platform' channel yet for Kopi Labs' shared matching bot (workspace_id is required); add with matching in January.

create table public.channels (
  id             uuid primary key default gen_random_uuid(),
  workspace_id   uuid not null references public.workspaces(id) on delete cascade,
  type           text not null check (type in ('telegram','whatsapp','instagram')),
  external_id    text not null,   -- telegram bot id, whatsapp phone_number_id, instagram page id
  secret_id      uuid,            -- vault.secrets id holding the token
  webhook_secret text not null default replace(gen_random_uuid()::text, '-', ''),
  status         text not null default 'active' check (status in ('active','disabled')),
  created_at     timestamptz not null default now(),
  unique (type, external_id)
);
create index channels_workspace_idx on public.channels(workspace_id);
alter table public.channels enable row level security;
create policy channels_read on public.channels for select using (public.is_staff(workspace_id));

-- Browser users see which channels exist, never the secret reference or webhook secret.
revoke all on public.channels from anon, authenticated;
grant select (id, workspace_id, type, external_id, status, created_at) on public.channels to authenticated;
grant all on public.channels to service_role;

create function public.set_channel(p_workspace uuid, p_type text, p_external_id text, p_token text) returns uuid
language plpgsql security definer set search_path = public, vault as $$
declare c uuid; sid uuid; ws uuid;
begin
  if not public.is_owner(p_workspace) then raise exception 'Only the owner can connect a channel'; end if;
  if p_type not in ('telegram','whatsapp','instagram') then raise exception 'Unknown channel type'; end if;
  if length(coalesce(p_token, '')) < 10 or coalesce(p_external_id, '') = '' then raise exception 'Token or channel id missing'; end if;
  if p_type = 'telegram' and split_part(p_token, ':', 1) <> p_external_id then
    raise exception 'Telegram bot id does not match the token'; end if;

  select id, secret_id, workspace_id into c, sid, ws from channels where type = p_type and external_id = p_external_id;
  if c is not null and ws <> p_workspace then raise exception 'This channel is already connected to another workspace'; end if;

  if c is null then
    sid := vault.create_secret(p_token, 'channel:' || p_type || ':' || p_external_id);
    insert into channels(workspace_id, type, external_id, secret_id) values (p_workspace, p_type, p_external_id, sid)
      returning id into c;
  else
    perform vault.update_secret(sid, p_token);
    update channels set status = 'active' where id = c;
  end if;
  return c;
end $$;

create function public.remove_channel(p_channel uuid) returns void
language plpgsql security definer set search_path = public, vault as $$
declare ch channels;
begin
  select * into ch from channels where id = p_channel;
  if ch.id is null then return; end if;
  if not public.is_owner(ch.workspace_id) then raise exception 'Only the owner can remove a channel'; end if;
  delete from channels where id = ch.id;
  delete from vault.secrets where id = ch.secret_id;
end $$;

-- Bot side (service role only): which workspace does this incoming chat belong to, and what is its token?
create function public.resolve_channel(p_type text, p_external_id text)
returns table(channel_id uuid, workspace_id uuid, webhook_secret text)
language sql stable security definer set search_path = public as $$
  select id, workspace_id, webhook_secret from channels
  where type = p_type and external_id = p_external_id and status = 'active'
$$;

create function public.get_channel_token(p_channel uuid) returns text
language sql stable security definer set search_path = public, vault as $$
  select s.decrypted_secret from channels c join vault.decrypted_secrets s on s.id = c.secret_id
  where c.id = p_channel and c.status = 'active'
$$;

revoke execute on function public.set_channel(uuid, text, text, text), public.remove_channel(uuid),
  public.resolve_channel(text, text), public.get_channel_token(uuid) from public, anon, authenticated;
grant execute on function public.set_channel(uuid, text, text, text), public.remove_channel(uuid) to authenticated, service_role;
grant execute on function public.resolve_channel(text, text), public.get_channel_token(uuid) to service_role;
