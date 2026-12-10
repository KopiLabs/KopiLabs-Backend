-- bot_set_student_level: a parent changes (or confirms) one of their children's level in the bot ("Change level",
-- "Ben, P5: still right?"). Levels change every January. Writes contacts.level and custom.level_set_at (the time it
-- was set or confirmed; read by bot_list_students), nothing else.
-- Only that business, only a student record whose parent_id is that parent, and only after the parent agreed to the
-- notice (as bot_book). Returns 'saved', or 'not_found' for anyone else's child, another business or an unknown id.
create function public.bot_set_student_level(p_workspace uuid, p_contact uuid, p_student uuid, p_level text)
returns text language plpgsql security definer set search_path = public as $$
declare v_level text := trim(coalesce(p_level, '')); agreed timestamptz;
begin
  if v_level = '' or length(v_level) > 40 then raise exception 'Level is required'; end if;
  select c.consent_at into agreed from contacts c where c.id = p_contact and c.workspace_id = p_workspace and c.kind = 'parent';
  if not found then return 'not_found'; end if;
  if agreed is null then raise exception 'Consent is required'; end if;
  update contacts
     set level = v_level, custom = coalesce(custom, '{}'::jsonb) || jsonb_build_object('level_set_at', now())
   where id = p_student and workspace_id = p_workspace and kind = 'student' and parent_id = p_contact;
  if not found then return 'not_found'; end if;
  return 'saved';
end $$;

revoke execute on function public.bot_set_student_level(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.bot_set_student_level(uuid, uuid, uuid, text) to service_role;
