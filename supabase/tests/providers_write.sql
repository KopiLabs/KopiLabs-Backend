-- Only owners and admins can add, change or remove a business's providers; every member can still read them;
-- other businesses and signed-out visitors can do nothing. Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@test.test'), ('00000000-0000-0000-0000-0000000000a2', 'admin@test.test'),
  ('00000000-0000-0000-0000-0000000000a3', 'tutor@test.test'), ('00000000-0000-0000-0000-0000000000b1', 'other@test.test');
insert into public.workspaces(id, name, slug) values
  ('10000000-0000-0000-0000-00000000000a', 'A', 'biz-a'), ('10000000-0000-0000-0000-00000000000b', 'B', 'biz-b');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'admin'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a3', 'provider'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');
insert into public.providers(id, workspace_id, name, user_id) values
  ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Tan', '00000000-0000-0000-0000-0000000000a3'),
  ('20000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'Lim', null),
  ('20000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'Bee', null);

set local role authenticated;

-- the owner: read, add, rename, remove (own business only)
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ declare n int; begin
  if (select count(*) from public.providers) <> 2 then raise exception 'FAIL: owner should see exactly their 2 providers'; end if;
  insert into public.providers(workspace_id, name) values ('10000000-0000-0000-0000-00000000000a', 'New');
  update public.providers set name = 'Lim2' where id = '20000000-0000-0000-0000-0000000000a2'; get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: owner could not rename'; end if;
  update public.providers set active = false where id = '20000000-0000-0000-0000-0000000000b1'; get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: owner changed another business'' provider'; end if;
  begin insert into public.providers(workspace_id, name) values ('10000000-0000-0000-0000-00000000000b', 'Sneak'); raise exception 'FAIL: owner added to another business';
  exception when insufficient_privilege then null; end;
  delete from public.providers where name = 'New'; get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: owner could not remove'; end if;
end $$;

-- an admin may too
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ declare n int; begin
  update public.providers set name = 'Lim3' where id = '20000000-0000-0000-0000-0000000000a2'; get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: admin could not rename'; end if;
end $$;

-- a plain provider: can read, cannot add, rename, hide or remove anyone (not even themselves)
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a3"}';
do $$ declare n int; begin
  if (select count(*) from public.providers) <> 2 then raise exception 'FAIL: provider should still read their business''s providers'; end if;
  update public.providers set name = 'HACKED' where id = '20000000-0000-0000-0000-0000000000a2'; get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: provider renamed another provider'; end if;
  update public.providers set active = false where id = '20000000-0000-0000-0000-0000000000a1'; get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: provider changed their own row'; end if;
  delete from public.providers where id = '20000000-0000-0000-0000-0000000000a2'; get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: provider deleted another provider'; end if;
  begin insert into public.providers(workspace_id, name) values ('10000000-0000-0000-0000-00000000000a', 'Mine'); raise exception 'FAIL: provider added a provider';
  exception when insufficient_privilege then null; end;
end $$;

-- the owner of the other business sees only theirs and changes nothing here
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$ declare n int; begin
  if (select count(*) from public.providers) <> 1 then raise exception 'FAIL: other owner sees the wrong providers'; end if;
  update public.providers set name = 'X' where workspace_id = '10000000-0000-0000-0000-00000000000a'; get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: other business changed our provider'; end if;
end $$;

-- signed out: nothing
reset role;
set local role anon;
do $$ begin
  begin perform 1 from public.providers; raise exception 'FAIL: signed-out visitor can read providers';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- creating a business still seeds its solo provider (create_workspace bypasses the rule)
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$ declare w uuid; begin
  w := public.create_workspace('Solo S', 'solo', 'salon');
  if (select count(*) from public.providers where workspace_id = w) <> 1 then raise exception 'FAIL: solo business has no provider'; end if;
end $$;
reset role;

select 'PASS' as result;
rollback;
