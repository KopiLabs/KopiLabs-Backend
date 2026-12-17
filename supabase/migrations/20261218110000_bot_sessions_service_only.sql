-- bot_sessions: only the bot (service role) reads or writes it. Not add-only: it takes away the members' read
-- access the first schema gave (bot_sessions_read, grant select to authenticated). Since the bot hosting
-- migration (20261218100000) the rows hold a parent's unfinished booking (the child's name, level, school), and
-- any member of the centre, tutors included, could read them through the API. Nothing in web/ reads this table
-- (checked 17 Dec). RLS stays on with no policy, so only the service role, which skips RLS, gets through.

drop policy if exists bot_sessions_read on public.bot_sessions;
revoke all on public.bot_sessions from anon, authenticated;
