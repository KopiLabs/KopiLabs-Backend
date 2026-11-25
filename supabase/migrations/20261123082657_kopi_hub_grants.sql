grant usage on schema public to authenticated, service_role;

grant select, insert, update, delete on
  public.subjects, public.tutors, public.contacts, public.leads, public.slots, public.bookings,
  public.custom_fields, public.faq, public.activity
to authenticated;
grant select, update on public.centres to authenticated;
grant select, delete on public.centre_members to authenticated;
grant select on public.bot_sessions to authenticated;

grant all on all tables in schema public to service_role;

revoke all on all tables in schema public from anon;
