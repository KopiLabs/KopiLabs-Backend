-- bot_list_students: a parent's children (id, name, level), for the bot's child buttons ("Ben (P5)").
-- Read only. Only that business, and only children whose parent_id is that parent contact of that business:
-- an unknown contact, a student id or another business's contact gives an empty list.
-- Every student record is listed whatever its status (bot_book also reuses one by name whatever its status).
create function public.bot_list_students(p_workspace uuid, p_contact uuid)
returns table(id uuid, name text, level text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query select s.id, s.name, coalesce(s.level, '')
               from contacts s
               join contacts p on p.id = s.parent_id
               where p.id = p_contact and p.workspace_id = p_workspace and p.kind = 'parent'
                 and s.workspace_id = p_workspace and s.kind = 'student'
               order by lower(s.name), s.id;
end $$;

revoke execute on function public.bot_list_students(uuid, uuid) from public, anon, authenticated;
grant execute on function public.bot_list_students(uuid, uuid) to service_role;
