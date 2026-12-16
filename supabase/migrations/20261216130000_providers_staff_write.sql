-- Who may change the providers (tutors, stylists, designers...) of a business.
-- Until now one rule ("tutors_all") let ANY member of a business, including a plain provider, rename or delete every provider.
-- Now every member can still READ the list; only owners and admins can add, change or remove providers.
-- The bot and create_workspace are unaffected (service role / security definer). Providers still manage their own working hours
-- through availability_rules, which has its own rule.
drop policy tutors_all on public.providers;

create policy providers_read on public.providers
  for select to authenticated using (public.is_member(workspace_id));

create policy providers_staff_write on public.providers
  for all to authenticated using (public.is_staff(workspace_id)) with check (public.is_staff(workspace_id));
