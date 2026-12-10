-- bot_list_students: a parent's children (id, name, level, level_set_at), for the bot's child buttons ("Ben (P5)").
-- Read only. Only that business, and only children whose parent_id is that parent contact of that business:
-- an unknown contact, a student id or another business's contact gives an empty list.
-- Every student record is listed whatever its status (bot_book also reuses one by name whatever its status).
--
-- level_set_at = when the level was last set or confirmed, so the bot can ask "still right?" after the school year
-- changes. The latest of: custom->>'level_set_at' (written by bot_set_student_level, also when a parent confirms
-- the same level), the last audit_log update of the level column (staff edits too), and created_at (bot_book saves
-- the level when it creates the record). contacts.updated_at is not used: its trigger moves it on any change.
-- A custom value that isn't a time is ignored, never an error.
create function public.bot_list_students(p_workspace uuid, p_contact uuid)
returns table(id uuid, name text, level text, level_set_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare r record; v_custom timestamptz;
begin
  for r in select s.id, s.name, coalesce(s.level, '') as level, s.created_at, s.custom->>'level_set_at' as custom_at,
                  (select max(a.at) from audit_log a
                    where a.workspace_id = p_workspace and a.table_name = 'contacts' and a.row_id = s.id
                      and a.action = 'update' and 'level' = any (a.changed)) as audited_at
             from contacts s
             join contacts p on p.id = s.parent_id
            where p.id = p_contact and p.workspace_id = p_workspace and p.kind = 'parent'
              and s.workspace_id = p_workspace and s.kind = 'student'
            order by lower(s.name), s.id
  loop
    v_custom := null;
    if r.custom_at is not null then
      begin v_custom := r.custom_at::timestamptz; exception when others then v_custom := null; end;
    end if;
    id := r.id; name := r.name; level := r.level;
    level_set_at := greatest(r.created_at, r.audited_at, v_custom);
    return next;
  end loop;
end $$;

revoke execute on function public.bot_list_students(uuid, uuid) from public, anon, authenticated;
grant execute on function public.bot_list_students(uuid, uuid) to service_role;
