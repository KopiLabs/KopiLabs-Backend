-- Tenant isolation + role check. Run against the dev project; rolls back, leaves nothing behind.
-- Any failure raises an exception. "PASS" at the end means everything held.
begin;

insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'owner-b@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'prov-a@test.invalid');

insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'provider');
insert into public.contacts(workspace_id, kind, name) values
  ('10000000-0000-0000-0000-00000000000a', 'parent', 'A-parent'),
  ('10000000-0000-0000-0000-00000000000b', 'parent', 'B-parent');
insert into public.leads(workspace_id, parent_name) values
  ('10000000-0000-0000-0000-00000000000a', 'A-lead');
insert into public.services(workspace_id, name, duration_min) values
  ('10000000-0000-0000-0000-00000000000b', 'B-service', 60);

set local role authenticated;

-- Owner A sees only A's contacts and no services from B.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  if (select count(*) from public.contacts) <> 1 or (select name from public.contacts) <> 'A-parent'
    then raise exception 'FAIL: owner A sees other data'; end if;
  if (select count(*) from public.services) <> 0 then raise exception 'FAIL: owner A sees B services'; end if;
  if (select count(*) from public.leads) <> 1 then raise exception 'FAIL: owner A cannot see own leads'; end if;
  begin
    insert into public.contacts(workspace_id, kind, name)
      values ('10000000-0000-0000-0000-00000000000b', 'parent', 'sneaky');
    raise exception 'FAIL: owner A wrote into B';
  exception when insufficient_privilege then null; end;
end $$;

-- Provider in A has no bookings yet, so sees no contacts and no leads pipeline.
-- (Scoped access with bookings is covered in functions_and_provider_scope.sql.)
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  if (select count(*) from public.contacts) <> 0 then raise exception 'FAIL: provider contact view'; end if;
  if (select count(*) from public.leads) <> 0 then raise exception 'FAIL: provider sees leads'; end if;
end $$;

-- A stranger sees nothing.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000ff"}';
do $$ begin
  if (select count(*) from public.contacts) <> 0 then raise exception 'FAIL: stranger sees contacts'; end if;
end $$;

reset role;
select 'PASS' as result;
rollback;
