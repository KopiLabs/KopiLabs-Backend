-- The dashboard's "Waiting for staff" panel: owners and admins of a business may READ their own business's
-- "talk to staff" threads. Read only: the bot still writes through bot_open_thread / bot_close_thread.
-- A tutor (provider) sees nothing. Another business's threads are never visible.
grant select on public.staff_threads to authenticated;

create policy staff_threads_staff_read on public.staff_threads
  for select to authenticated using (public.is_staff(workspace_id));
