-- Security fix. set_channel compared the existing channel's workspace with `<>`, which is NULL (not true) when the
-- existing channel is the shared Kopi Labs bot (no workspace). The guard did not fire, so any business owner could call
-- set_channel with the shared bot's id and overwrite its token in Vault. `is distinct from` treats NULL correctly.
create or replace function public.set_channel(p_workspace uuid, p_type text, p_external_id text, p_token text) returns uuid
language plpgsql security definer set search_path = public, vault as $$
declare c uuid; sid uuid; ws uuid;
begin
  if not public.is_owner(p_workspace) then raise exception 'Only the owner can connect a channel'; end if;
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
