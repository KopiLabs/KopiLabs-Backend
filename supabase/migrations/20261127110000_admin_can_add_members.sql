-- Blueprint p.3: "the owner or admin invites providers". Owner or admin can add a provider;
-- only the owner can add an admin; solo workspaces (one person) have no team.
-- Same signature, so create or replace is safe.
create or replace function public.add_member(p_workspace uuid, p_email text, p_role text default 'provider') returns text
language plpgsql security definer set search_path = public as $$
declare u uuid; w workspaces;
begin
  if not public.is_staff(p_workspace) then raise exception 'Only the owner or admin can add team members'; end if;
  if p_role not in ('admin','provider') then raise exception 'Role must be admin or provider'; end if;
  if p_role = 'admin' and not public.is_owner(p_workspace) then raise exception 'Only the owner can add an admin'; end if;
  select * into w from workspaces where id = p_workspace;
  if w.type = 'solo' then raise exception 'A solo workspace has no team'; end if;
  select id into u from auth.users where lower(email) = lower(trim(p_email));
  if u is null then return 'not_found'; end if;
  insert into members(workspace_id, user_id, role) values (p_workspace, u, p_role) on conflict do nothing;
  return 'added';
end $$;
