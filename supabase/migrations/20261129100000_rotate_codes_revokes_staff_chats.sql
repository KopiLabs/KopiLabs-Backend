-- Rotating the unlock codes now actually cuts access. Before, chats that had already unlocked as tutor/admin kept their
-- role after a rotation, so someone who left the business could keep receiving alerts and using the staff menu.
-- Now every tutor/admin chat of the workspace goes back to a normal parent chat and must unlock again with a new code.
-- (Used when a tutor or admin leaves; a per-person login link for staff is planned for after the web app exists.)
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
end $$;
