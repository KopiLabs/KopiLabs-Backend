-- bot_booking_source: where one business's booking was made ('bot', 'web' or 'crm'), read only (changes nothing).
-- The booking alert payload (_booking_payload) has no source, so the bot's staff alert for a parent's booking can only
-- say "the bot or the booking page"; with this it says which. Returns null for a booking that isn't this business's
-- (or doesn't exist). Only the bot's server key (service_role) can call it.
-- Add only: no table, column, policy or existing function changes.
create function public.bot_booking_source(p_workspace uuid, p_booking uuid)
returns text
language sql stable security definer set search_path = public as $$
  select b.source from bookings b where b.id = p_booking and b.workspace_id = p_workspace
$$;

revoke execute on function public.bot_booking_source(uuid, uuid) from public, anon, authenticated;
grant execute on function public.bot_booking_source(uuid, uuid) to service_role;
