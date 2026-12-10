-- bot_find_contact: the parent contact for one chat in one business, read only (creates and changes nothing).
-- Lets the bot check consent before "I agree" without bot_get_or_create_contact making a "Parent" placeholder
-- (blueprint p.13: nothing stored before consent), and know whether a phone is already saved.
-- Returns one row, or no row when this chat has no contact in this business.
--   consent_version: the latest consent_records.version (as bot_get_consent), '' when none.
--   has_phone: whether a phone is saved. A yes/no only: the number itself is never returned.
create function public.bot_find_contact(p_workspace uuid, p_channel text, p_chat_id text)
returns table(id uuid, name text, consent_at timestamptz, consent_version text, has_phone boolean)
language sql stable security definer set search_path = public as $$
  select c.id, c.name, c.consent_at, coalesce(r.version, ''), coalesce(trim(c.phone), '') <> ''
    from contacts c
    left join lateral (select x.version from consent_records x
                        where x.contact_id = c.id and x.workspace_id = p_workspace
                        order by x.agreed_at desc, x.id limit 1) r on true
   where c.workspace_id = p_workspace and c.kind = 'parent'
     and c.channel = p_channel and c.chat_id = p_chat_id
$$;

revoke execute on function public.bot_find_contact(uuid, text, text) from public, anon, authenticated;
grant execute on function public.bot_find_contact(uuid, text, text) to service_role;
