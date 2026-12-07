-- Audit log (written by triggers, values never stored, staff read only their own, nobody edits), shared rate limit,
-- reserved page names. Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'a@test.test'), ('00000000-0000-0000-0000-0000000000b1', 'b@test.test');
insert into public.workspaces(id, name, slug) values
  ('10000000-0000-0000-0000-00000000000a', 'A', 'biz-a'), ('10000000-0000-0000-0000-00000000000b', 'B', 'biz-b');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');
insert into public.contacts(id, workspace_id, kind, name, phone) values
  ('40000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'parent', 'Secret Name', '+65 9999 0000');
update public.contacts set name = 'Other Name' where id = '40000000-0000-0000-0000-00000000000a';
update public.contacts set name = 'Other Name' where id = '40000000-0000-0000-0000-00000000000a';   -- no change, no row
delete from public.contacts where id = '40000000-0000-0000-0000-00000000000a';

-- page names
do $$ declare s text; begin
  insert into public.workspaces(name) values ('Privacy') returning slug into s;
  if s not like 'workspace%' then raise exception 'FAIL: reserved name used as slug: %', s; end if;
  begin update public.workspaces set slug = 'tutors' where id = '10000000-0000-0000-0000-00000000000a'; raise exception 'FAIL: reserved slug taken';
  exception when check_violation then null; end;
end $$;

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  if (select string_agg(action, ',' order by id) from public.audit_log where table_name = 'contacts') <> 'insert,update,delete'
    then raise exception 'FAIL: contact trail'; end if;
  if (select changed from public.audit_log where table_name = 'contacts' and action = 'update') <> array['name'] then raise exception 'FAIL: changed columns'; end if;
  if exists (select 1 from public.audit_log l where l::text like '%Secret%' or l::text like '%9999%') then raise exception 'FAIL: values stored'; end if;
  if exists (select 1 from public.audit_log where workspace_id <> '10000000-0000-0000-0000-00000000000a') then raise exception 'FAIL: sees another business'; end if;
  update public.workspaces set hours = 'Mon' where id = '10000000-0000-0000-0000-00000000000a';
  if not exists (select 1 from public.audit_log where table_name = 'workspaces' and actor = '00000000-0000-0000-0000-0000000000a1' and 'hours' = any(changed))
    then raise exception 'FAIL: actor not recorded'; end if;
  begin delete from public.audit_log; raise exception 'FAIL: staff erased the log'; exception when insufficient_privilege then null; end;
  begin perform public.web_allow('k', 1, 60); raise exception 'FAIL: signed-in user used the limiter'; exception when insufficient_privilege then null; end;
end $$;

reset role;
set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$ begin
  if not public.web_allow('book:x', 2, 600) or not public.web_allow('book:x', 2, 600) then raise exception 'FAIL: limited too early'; end if;
  if public.web_allow('book:x', 2, 600) then raise exception 'FAIL: limit ignored'; end if;
  if not public.web_allow('book:y', 2, 600) then raise exception 'FAIL: keys share a limit'; end if;
  begin update public.audit_log set actor = null; raise exception 'FAIL: server edited the log'; exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
