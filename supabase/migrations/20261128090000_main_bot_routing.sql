-- Shared Kopi Labs bot routing (decision 2026-11-28).
-- A chat arrives on the shared bot; the bot asks route_chat which business it belongs to:
-- deep link (?start=<slug>) > remembered business > ask. Tutors/admins unlock with codes.
-- Also closes two holes found while designing this:
--   * the admin code was readable by every member (a tutor could unlock admin in the bot)
--   * the owner could update their own plan/billing column through the API.
-- shortcut: phone-number matching ("are you a parent at X?") is not built; needs phone normalisation.

-- 1. Slug (public handle, also used in the booking page URL) and opt-in listing ---------------------
alter table public.workspaces add column slug text, add column listed boolean not null default false;
update public.workspaces
   set slug = coalesce(nullif(trim(both '-' from left(regexp_replace(lower(name), '[^a-z0-9]+', '-', 'g'), 30)), ''), 'workspace')
              || '-' || substr(replace(id::text, '-', ''), 1, 4);
alter table public.workspaces alter column slug set not null;
alter table public.workspaces
  add constraint workspaces_slug_key unique (slug),
  add constraint workspaces_slug_format check (slug ~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$'),
  add constraint workspaces_slug_reserved check (slug not in ('admin','tutor','start','help','api','www','kopilabs','book','app','login','support')),
  add constraint workspaces_tutor_code_key unique (tutor_code),
  add constraint workspaces_admin_code_key unique (admin_code),
  add constraint workspaces_codes_differ check (tutor_code <> admin_code);

-- New codes come from a CSPRNG (gen_random_uuid), 10 chars; existing ones are kept (rotate to replace).
alter table public.workspaces
  alter column tutor_code set default upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10)),
  alter column admin_code set default upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));

create function public.workspaces_set_slug() returns trigger language plpgsql as $$
declare base text; cand text;
begin
  if new.slug is not null then return new; end if;
  base := trim(both '-' from left(regexp_replace(lower(new.name), '[^a-z0-9]+', '-', 'g'), 30));
  if length(base) < 3 or base in ('admin','tutor','start','help','api','www','kopilabs','book','app','login','support')
    then base := 'workspace'; end if;
  cand := base;
  while exists (select 1 from public.workspaces where slug = cand) loop
    cand := base || '-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 4);
  end loop;
  new.slug := cand;
  return new;
end $$;
create trigger workspaces_slug before insert on public.workspaces
  for each row execute function public.workspaces_set_slug();

-- 2. Column privileges: no self-upgrading the plan, codes not readable by members ------------------
revoke select, update on public.workspaces from authenticated;
grant select (id, name, short_name, address, phone, hours, timezone, settings, created_at, type, template, plan, labels, branding, slug, listed)
  on public.workspaces to authenticated;
grant update (name, short_name, address, phone, hours, timezone, settings, labels, branding, slug, listed)
  on public.workspaces to authenticated;

-- Staff get the tutor code; only the owner also gets the admin code.
create function public.workspace_codes(p_workspace uuid) returns table(tutor_code text, admin_code text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_staff(p_workspace) then raise exception 'Not allowed'; end if;
  return query select w.tutor_code, case when public.is_owner(p_workspace) then w.admin_code end
               from workspaces w where w.id = p_workspace;
end $$;

create function public.rotate_workspace_codes(p_workspace uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner(p_workspace) then raise exception 'Only the owner can rotate codes'; end if;
  update workspaces
     set tutor_code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10)),
         admin_code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))
   where id = p_workspace;
end $$;

revoke execute on function public.workspace_codes(uuid), public.rotate_workspace_codes(uuid) from public, anon;
grant execute on function public.workspace_codes(uuid), public.rotate_workspace_codes(uuid) to authenticated, service_role;

-- 3. Platform channel = a channel with no workspace (the shared bot) ----------------------------------
alter table public.channels alter column workspace_id drop not null;

create function public.register_platform_channel(p_type text, p_external_id text, p_token text) returns uuid
language plpgsql security definer set search_path = public, vault as $$
declare c uuid; sid uuid;
begin
  if p_type not in ('telegram','whatsapp','instagram') then raise exception 'Unknown channel type'; end if;
  if length(coalesce(p_token, '')) < 10 or coalesce(p_external_id, '') = '' then raise exception 'Token or channel id missing'; end if;
  if p_type = 'telegram' and split_part(p_token, ':', 1) <> p_external_id then
    raise exception 'Telegram bot id does not match the token'; end if;
  select id, secret_id into c, sid from channels where type = p_type and external_id = p_external_id;
  if c is not null and exists (select 1 from channels where id = c and workspace_id is not null)
    then raise exception 'This channel belongs to a workspace'; end if;
  if c is null then
    sid := vault.create_secret(p_token, 'channel:' || p_type || ':' || p_external_id);
    insert into channels(workspace_id, type, external_id, secret_id) values (null, p_type, p_external_id, sid) returning id into c;
  else
    perform vault.update_secret(sid, p_token);
  end if;
  return c;
end $$;

-- 4. Which business is each chat talking to, and as whom -------------------------------------------
create table public.chat_links (
  channel_id   uuid not null references public.channels(id) on delete cascade,
  chat_id      text not null,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  role         text not null default 'parent' check (role in ('parent','tutor','admin')),
  is_current   boolean not null default true,
  last_used_at timestamptz not null default now(),
  primary key (channel_id, chat_id, workspace_id)
);
create unique index chat_links_current_uidx on public.chat_links(channel_id, chat_id) where is_current;
create index chat_links_workspace_idx on public.chat_links(workspace_id);

create table public.code_attempts (
  channel_id uuid not null references public.channels(id) on delete cascade,
  chat_id    text not null,
  tried_at   timestamptz not null default now()
);
create index code_attempts_idx on public.code_attempts(channel_id, chat_id, tried_at);

alter table public.chat_links enable row level security;     -- no policies: service role only
alter table public.code_attempts enable row level security;
revoke all on public.chat_links, public.code_attempts from anon, authenticated;
grant all on public.chat_links, public.code_attempts to service_role;

create function public._link_chat(p_channel uuid, p_chat text, p_workspace uuid, p_role text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update chat_links set is_current = false
   where channel_id = p_channel and chat_id = p_chat and is_current and workspace_id <> p_workspace;
  insert into chat_links(channel_id, chat_id, workspace_id, role) values (p_channel, p_chat, p_workspace, p_role)
  on conflict (channel_id, chat_id, workspace_id) do update
    set is_current = true, last_used_at = now(),
        role = case when excluded.role = 'parent' then chat_links.role else excluded.role end;  -- never downgrade
end $$;

-- 5. Bot entry point (service role): which business is this chat for? ---------------------------------
create function public.route_chat(p_type text, p_external_id text, p_chat_id text, p_start_param text default null)
returns table(mode text, workspace_id uuid, channel_id uuid, role text, workspace_name text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare ch channels; w workspaces; l chat_links;
begin
  select * into ch from channels c where c.type = p_type and c.external_id = p_external_id and c.status = 'active';
  if ch.id is null then
    return query select 'unknown_channel'::text, null::uuid, null::uuid, null::text, null::text; return;
  end if;

  if ch.workspace_id is not null then          -- a business's own bot: the workspace is fixed
    select * into w from workspaces x where x.id = ch.workspace_id;
  else                                          -- the shared bot: deep link, then memory
    if p_start_param is not null then
      select * into w from workspaces x where x.slug = lower(trim(p_start_param));
    end if;
    if w.id is null then
      select x.* into w from chat_links cl join workspaces x on x.id = cl.workspace_id
       where cl.channel_id = ch.id and cl.chat_id = p_chat_id and cl.is_current;
    end if;
  end if;

  if w.id is null then
    return query select 'ask'::text, null::uuid, ch.id, null::text, null::text; return;
  end if;
  perform public._link_chat(ch.id, p_chat_id, w.id, 'parent');
  select * into l from chat_links cl where cl.channel_id = ch.id and cl.chat_id = p_chat_id and cl.workspace_id = w.id;
  return query select 'workspace'::text, w.id, ch.id, l.role, w.name;
end $$;

-- Listed businesses only; typing a slug still works for unlisted ones (see choose_workspace).
create function public.search_workspaces(p_query text) returns table(slug text, name text)
language sql stable security definer set search_path = public as $$
  select w.slug, w.name from workspaces w
  where w.listed and length(trim(p_query)) >= 2
    and (position(lower(trim(p_query)) in lower(w.name)) > 0 or position(lower(trim(p_query)) in w.slug) > 0)
  order by w.name limit 5
$$;

create function public.choose_workspace(p_channel uuid, p_chat_id text, p_slug text)
returns table(workspace_id uuid, workspace_name text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare ch channels; w workspaces;
begin
  select * into ch from channels c where c.id = p_channel and c.status = 'active' and c.workspace_id is null;
  if ch.id is null then return; end if;           -- only the shared bot lets a chat pick a business
  select * into w from workspaces x where x.slug = lower(trim(p_slug));
  if w.id is null then return; end if;
  perform public._link_chat(ch.id, p_chat_id, w.id, 'parent');
  return query select w.id, w.name;
end $$;

-- Tutor / admin unlock by code, with a lockout (5 wrong tries per chat per 15 minutes).
create function public.unlock_role(p_channel uuid, p_chat_id text, p_code text)
returns table(workspace_id uuid, role text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare w workspaces; code text := upper(trim(coalesce(p_code, ''))); r text;
begin
  delete from code_attempts where tried_at < now() - interval '1 day';
  if (select count(*) from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id
        and a.tried_at > now() - interval '15 minutes') >= 5
    then raise exception 'Too many attempts, try again later'; end if;

  select * into w from workspaces x where x.tutor_code = code or x.admin_code = code limit 1;
  if w.id is null or code = '' then
    insert into code_attempts(channel_id, chat_id) values (p_channel, p_chat_id);
    return;
  end if;
  r := case when w.admin_code = code then 'admin' else 'tutor' end;
  delete from code_attempts a where a.channel_id = p_channel and a.chat_id = p_chat_id;
  perform public._link_chat(p_channel, p_chat_id, w.id, r);
  return query select w.id, r;
end $$;

revoke execute on function public.register_platform_channel(text, text, text), public._link_chat(uuid, text, uuid, text),
  public.route_chat(text, text, text, text), public.search_workspaces(text),
  public.choose_workspace(uuid, text, text), public.unlock_role(uuid, text, text) from public, anon, authenticated;
grant execute on function public.register_platform_channel(text, text, text), public._link_chat(uuid, text, uuid, text),
  public.route_chat(text, text, text, text), public.search_workspaces(text),
  public.choose_workspace(uuid, text, text), public.unlock_role(uuid, text, text) to service_role;
