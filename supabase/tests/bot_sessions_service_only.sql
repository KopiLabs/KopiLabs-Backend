-- bot_sessions_service_only: a member of the centre (owner or tutor) can't read, write or delete its bot notes;
-- the service role still can. Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'tutor-a@test.invalid');
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'provider');
insert into public.bot_sessions(workspace_id, key, channel, chat_id, state_data) values
  ('10000000-0000-0000-0000-00000000000a', 'telegram:111', 'telegram', '111',
   '{"conversation":{"booking_draft":{"child":{"name":"Ben"}}}}');

do $$ begin
  if exists (select 1 from pg_policies where tablename = 'bot_sessions') then raise exception 'FAIL: a policy is left'; end if;
  if has_table_privilege('authenticated', 'public.bot_sessions', 'select') then raise exception 'FAIL: authenticated may select'; end if;
  if has_table_privilege('anon', 'public.bot_sessions', 'select') then raise exception 'FAIL: anon may select'; end if;
end $$;

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  begin
    perform 1 from public.bot_sessions;
    raise exception 'FAIL: a tutor read the bot notes';
  exception when insufficient_privilege then null; end;
  begin
    delete from public.bot_sessions;
    raise exception 'FAIL: a tutor deleted bot notes';
  exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin
    perform 1 from public.bot_sessions;
    raise exception 'FAIL: an owner read the bot notes';
  exception when insufficient_privilege then null; end;
end $$;

reset role;
set local role service_role;
do $$ begin
  if (select count(*) from public.bot_sessions) <> 1 then raise exception 'FAIL: the bot can no longer read its notes'; end if;
  if public.bot_session_get('10000000-0000-0000-0000-00000000000a', 'telegram:111') is null then
    raise exception 'FAIL: bot_session_get';
  end if;
  update public.bot_sessions set state_data = '{}' where key = 'telegram:111';
  if not found then raise exception 'FAIL: the bot can no longer write its notes'; end if;
end $$;
reset role;

select 'PASS' as result;
rollback;
