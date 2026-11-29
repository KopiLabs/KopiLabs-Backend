-- A chat's role only ever goes up here: admin > tutor > parent. Before, typing the tutor code from an admin chat
-- demoted it to tutor. (Demotion happens deliberately elsewhere: bot_revoke_staff_chat and rotating the codes.)
create or replace function public._link_chat(p_channel uuid, p_chat text, p_workspace uuid, p_role text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update chat_links set is_current = false
   where channel_id = p_channel and chat_id = p_chat and is_current and workspace_id <> p_workspace;
  insert into chat_links(channel_id, chat_id, workspace_id, role) values (p_channel, p_chat, p_workspace, p_role)
  on conflict (channel_id, chat_id, workspace_id) do update
    set is_current = true, last_used_at = now(),
        role = case
          when excluded.role = 'parent' then chat_links.role
          when excluded.role = 'tutor' and chat_links.role = 'admin' then 'admin'
          else excluded.role end;
end $$;
