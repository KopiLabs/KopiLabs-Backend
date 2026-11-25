-- Providers see only the customers and bookings they serve (blueprint p.3).
-- Owner/admin keep full access. The bot uses the service role, so it is unaffected.

drop policy contacts_all on public.contacts;
create policy contacts_staff on public.contacts for all
  using (public.is_staff(workspace_id)) with check (public.is_staff(workspace_id));
create policy contacts_provider_read on public.contacts for select using (
  exists (select 1 from public.bookings b
          where b.workspace_id = contacts.workspace_id
            and public.is_own_provider(b.provider_id)
            and contacts.id in (b.student_contact_id, b.parent_contact_id)));

drop policy bookings_all on public.bookings;
create policy bookings_staff on public.bookings for all
  using (public.is_staff(workspace_id)) with check (public.is_staff(workspace_id));
create policy bookings_provider_read on public.bookings for select
  using (public.is_own_provider(provider_id));
-- Attendance and notes on their own lessons.
create policy bookings_provider_update on public.bookings for update
  using (public.is_own_provider(provider_id)) with check (public.is_own_provider(provider_id));

-- Notes: providers can read and add them on customers they can already see
-- (the subquery runs under the contacts policy above).
drop policy activity_all on public.activity;
create policy activity_staff on public.activity for all
  using (public.is_staff(workspace_id)) with check (public.is_staff(workspace_id));
create policy activity_provider_read on public.activity for select
  using (exists (select 1 from public.contacts c where c.id = activity.contact_id));
create policy activity_provider_insert on public.activity for insert
  with check (public.is_member(workspace_id)
              and exists (select 1 from public.contacts c where c.id = activity.contact_id));
