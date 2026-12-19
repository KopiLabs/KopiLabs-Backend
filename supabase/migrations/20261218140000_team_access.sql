-- Team and access: invite people with a link, change a role, remove access. Replaces adding people by hand.
--   team_invites            one invite = one email, one role, one use, 7 days; only a hash of the link's secret is stored
--   create_team_invite()    owner/admin make an invite and get the secret once (admin invites: owner only)
--   team_invite_preview()   what the join page shows before login: business, role, masked email, state
--   accept_team_invite()    the signed-in person joins; their login email must match the invite
--   revoke_team_invite()    cancel a pending invite
--   set_member_role()       change a role; the owner can't be changed; only the owner touches admins
--   remove_member()         remove access; unlinks their tutor profile and account-owner / follow-up assignments
-- Add-only for the bot: new table and functions, no bot_* function or existing policy changes. add_member() is left as it is.

create table public.team_invites (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  email        text not null check (email = lower(email) and length(email) between 5 and 200),
  role         text not null check (role in ('admin','front_desk','provider')),
  provider_id  uuid references public.providers(id) on delete set null,   -- staff: the tutor profile they are linked to on joining
  token_hash   text not null unique,
  created_by   uuid default auth.uid() references auth.users(id) on delete set null,
  created_at   timestamptz not null default now(),
  expires_at   timestamptz not null default now() + interval '7 days',
  accepted_by  uuid references auth.users(id) on delete set null,
  accepted_at  timestamptz,
  revoked_at   timestamptz
);
create index team_invites_workspace_idx on public.team_invites(workspace_id, created_at desc);
alter table public.team_invites enable row level security;
revoke all on public.team_invites from public, anon, authenticated;
grant select (id, workspace_id, email, role, provider_id, created_by, created_at, expires_at, accepted_by, accepted_at, revoked_at)
  on public.team_invites to authenticated;
grant all on public.team_invites to service_role;
create policy team_invites_staff_read on public.team_invites for select using (public.is_staff(workspace_id));
create trigger team_invites_audit after insert or update or delete on public.team_invites for each row execute function public._audit();

create function public._invite_hash(p_token text) returns text
language sql immutable as $$ select encode(sha256(convert_to(coalesce(p_token, ''), 'utf8')), 'hex') $$;
revoke execute on function public._invite_hash(text) from public, anon, authenticated;

create function public.create_team_invite(p_workspace uuid, p_email text, p_role text, p_provider uuid default null)
returns text language plpgsql security definer set search_path = public as $$
declare e text := lower(trim(coalesce(p_email, ''))); tok text; w workspaces;
begin
  if not public.is_staff(p_workspace) then raise exception 'Only the owner or admin can invite people' using hint = 'not_allowed'; end if;
  if p_role not in ('admin','front_desk','provider') then raise exception 'Pick admin, front desk or staff' using hint = 'bad_role'; end if;
  if p_role = 'admin' and not public.is_owner(p_workspace) then raise exception 'Only the owner can invite an admin' using hint = 'owner_only'; end if;
  select * into w from workspaces where id = p_workspace;
  if w.type = 'solo' then raise exception 'A solo workspace has no team' using hint = 'solo'; end if;
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(e) > 200 then raise exception 'That email does not look right' using hint = 'bad_email'; end if;
  if exists (select 1 from members m join auth.users u on u.id = m.user_id where m.workspace_id = p_workspace and lower(u.email) = e) then
    raise exception 'That person is already on the team' using hint = 'already_member';
  end if;
  if p_provider is not null and p_role <> 'provider' then raise exception 'Only staff are linked to a tutor profile' using hint = 'bad_role'; end if;
  if p_provider is not null and not exists (select 1 from providers where id = p_provider and workspace_id = p_workspace and user_id is null) then
    raise exception 'That profile is missing or already has a login' using hint = 'bad_provider';
  end if;
  update team_invites set revoked_at = now()                       -- a new invite for the same email replaces the old one
   where workspace_id = p_workspace and email = e and accepted_at is null and revoked_at is null;
  if (select count(*) from team_invites where workspace_id = p_workspace and accepted_at is null and revoked_at is null and expires_at > now()) >= 20 then
    raise exception 'Too many open invites. Cancel some first' using hint = 'too_many';
  end if;
  tok := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into team_invites(workspace_id, email, role, provider_id, token_hash) values (p_workspace, e, p_role, p_provider, public._invite_hash(tok));
  return tok;
end $$;

create function public.team_invite_preview(p_token text)
returns table(business text, role text, email_hint text, state text)
language sql stable security definer set search_path = public as $$
  select w.name, i.role,
         left(split_part(i.email, '@', 1), 1) || '***@' || split_part(i.email, '@', 2),
         case when i.revoked_at is not null then 'revoked' when i.accepted_at is not null then 'used'
              when i.expires_at <= now() then 'expired' else 'open' end
  from team_invites i join workspaces w on w.id = i.workspace_id
  where i.token_hash = public._invite_hash(p_token)
$$;

create function public.accept_team_invite(p_token text) returns text
language plpgsql security definer set search_path = public as $$
declare i team_invites; mail text;
begin
  if auth.uid() is null then raise exception 'Log in first' using hint = 'not_allowed'; end if;
  select * into i from team_invites where token_hash = public._invite_hash(p_token) for update;
  if i.id is null then return 'not_found'; end if;
  if i.revoked_at is not null then return 'revoked'; end if;
  if i.accepted_at is not null then return 'used'; end if;
  if i.expires_at <= now() then return 'expired'; end if;
  select lower(email) into mail from auth.users where id = auth.uid();
  if mail is distinct from i.email then return 'wrong_email'; end if;
  if exists (select 1 from members where workspace_id = i.workspace_id and user_id = auth.uid()) then return 'already_member'; end if;
  insert into members(workspace_id, user_id, role) values (i.workspace_id, auth.uid(), i.role);
  if i.provider_id is not null then
    update providers set user_id = auth.uid() where id = i.provider_id and workspace_id = i.workspace_id and user_id is null;
  end if;
  update team_invites set accepted_at = now(), accepted_by = auth.uid() where id = i.id;
  return 'joined';
end $$;

create function public.revoke_team_invite(p_invite uuid) returns text
language plpgsql security definer set search_path = public as $$
declare i team_invites;
begin
  select * into i from team_invites where id = p_invite;
  if i.id is null or not public.is_staff(i.workspace_id) then raise exception 'Not allowed' using hint = 'not_allowed'; end if;
  if i.role = 'admin' and not public.is_owner(i.workspace_id) then raise exception 'Only the owner can cancel an admin invite' using hint = 'owner_only'; end if;
  update team_invites set revoked_at = now() where id = p_invite and accepted_at is null and revoked_at is null;
  return 'revoked';
end $$;

create function public.set_member_role(p_workspace uuid, p_user uuid, p_role text) returns text
language plpgsql security definer set search_path = public as $$
declare cur text;
begin
  if not public.is_staff(p_workspace) then raise exception 'Only the owner or admin can change roles' using hint = 'not_allowed'; end if;
  if p_role not in ('admin','front_desk','provider') then raise exception 'Pick admin, front desk or staff' using hint = 'bad_role'; end if;
  if p_user = auth.uid() then raise exception 'You can''t change your own role' using hint = 'self'; end if;
  select role into cur from members where workspace_id = p_workspace and user_id = p_user;
  if cur is null then raise exception 'That person is not on the team' using hint = 'not_member'; end if;
  if cur = 'owner' then raise exception 'The owner''s role can''t be changed' using hint = 'owner_locked'; end if;
  if (cur = 'admin' or p_role = 'admin') and not public.is_owner(p_workspace) then raise exception 'Only the owner can change admins' using hint = 'owner_only'; end if;
  update members set role = p_role where workspace_id = p_workspace and user_id = p_user;
  return 'changed';
end $$;

create function public.remove_member(p_workspace uuid, p_user uuid) returns text
language plpgsql security definer set search_path = public as $$
declare cur text;
begin
  if not public.is_staff(p_workspace) then raise exception 'Only the owner or admin can remove people' using hint = 'not_allowed'; end if;
  if p_user = auth.uid() then raise exception 'You can''t remove yourself' using hint = 'self'; end if;
  select role into cur from members where workspace_id = p_workspace and user_id = p_user;
  if cur is null then raise exception 'That person is not on the team' using hint = 'not_member'; end if;
  if cur = 'owner' then raise exception 'The owner can''t be removed' using hint = 'owner_locked'; end if;
  if cur = 'admin' and not public.is_owner(p_workspace) then raise exception 'Only the owner can remove an admin' using hint = 'owner_only'; end if;
  delete from members where workspace_id = p_workspace and user_id = p_user;
  update providers set user_id = null where workspace_id = p_workspace and user_id = p_user;
  update contacts set assigned_to = null where workspace_id = p_workspace and assigned_to = p_user;
  update follow_ups set assigned_to = null where workspace_id = p_workspace and assigned_to = p_user and done_at is null;
  return 'removed';
end $$;

revoke execute on function public.create_team_invite(uuid, text, text, uuid), public.accept_team_invite(text), public.revoke_team_invite(uuid),
  public.set_member_role(uuid, uuid, text), public.remove_member(uuid, uuid), public.team_invite_preview(text) from public, anon;
grant execute on function public.create_team_invite(uuid, text, text, uuid), public.accept_team_invite(text), public.revoke_team_invite(uuid),
  public.set_member_role(uuid, uuid, text), public.remove_member(uuid, uuid) to authenticated, service_role;
-- The join page shows the business and role before anyone has logged in; the 64-character secret is the key to it.
grant execute on function public.team_invite_preview(text) to anon, authenticated, service_role;
