-- Each centre has its own bot (decision 2026-12-07). Until the web app has a Settings screen, Kopi Labs connects it for the
-- centre with the service role. Signed-in users still have to be that business's owner. Everything else is unchanged.
create or replace function public.set_channel(p_workspace uuid, p_type text, p_external_id text, p_token text) returns uuid
language plpgsql security definer set search_path = public, vault as $$
declare c uuid; sid uuid; ws uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' and not coalesce(public.is_owner(p_workspace), false)
    then raise exception 'Only the owner can connect a channel'; end if;
  if not exists (select 1 from workspaces where id = p_workspace) then raise exception 'Unknown business'; end if;
  if p_type not in ('telegram','whatsapp','instagram') then raise exception 'Unknown channel type'; end if;
  if length(coalesce(p_token, '')) < 10 or coalesce(p_external_id, '') = '' then raise exception 'Token or channel id missing'; end if;
  if p_type = 'telegram' and split_part(p_token, ':', 1) <> p_external_id then
    raise exception 'Telegram bot id does not match the token'; end if;

  select id, secret_id, workspace_id into c, sid, ws from channels where type = p_type and external_id = p_external_id;
  if c is not null and ws is distinct from p_workspace then raise exception 'This channel is already connected to another workspace'; end if;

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
