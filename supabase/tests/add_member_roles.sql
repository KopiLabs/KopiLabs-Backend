-- add_member: owner/admin add providers, only owner adds admins, solo has no team. Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'admin@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a3', 'prov@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'new1@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b2', 'new2@test.invalid'),
  ('00000000-0000-0000-0000-0000000000d1', 'stranger@test.invalid');
insert into public.workspaces(id, name, type) values
  ('10000000-0000-0000-0000-00000000000a', 'Company', 'business'),
  ('10000000-0000-0000-0000-00000000000b', 'Solo',    'solo');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'admin'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a3', 'provider'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000a1', 'owner');
set local role authenticated;

-- Admin adds a provider, but not an admin or an owner.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  if public.add_member('10000000-0000-0000-0000-00000000000a', 'new1@test.invalid') <> 'added' then raise exception 'FAIL: admin could not add provider'; end if;
  if (select role from public.members where user_id = '00000000-0000-0000-0000-0000000000b1') <> 'provider' then raise exception 'FAIL: role not provider'; end if;
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000a', 'new2@test.invalid', 'admin');
    raise exception 'FAIL: admin added an admin';
  exception when raise_exception then if sqlerrm not like 'Only the owner can add an admin%' then raise; end if; end;
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000a', 'new2@test.invalid', 'owner');
    raise exception 'FAIL: owner role granted';
  exception when raise_exception then if sqlerrm not like 'Role must be%' then raise; end if; end;
  if (select count(*) from public.workspace_team('10000000-0000-0000-0000-00000000000a')) <> 4 then raise exception 'FAIL: admin team list'; end if;
end $$;

-- Owner adds an admin; solo workspace refuses.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  if public.add_member('10000000-0000-0000-0000-00000000000a', 'new2@test.invalid', 'admin') <> 'added' then raise exception 'FAIL: owner could not add admin'; end if;
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000b', 'new1@test.invalid');
    raise exception 'FAIL: solo workspace got a team member';
  exception when raise_exception then if sqlerrm not like 'A solo workspace%' then raise; end if; end;
end $$;

-- Provider and stranger cannot add.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a3"}';
do $$ begin
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000a', 'new1@test.invalid');
    raise exception 'FAIL: provider added member';
  exception when raise_exception then if sqlerrm not like 'Only the owner or admin%' then raise; end if; end;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d1"}';
do $$ begin
  begin
    perform public.add_member('10000000-0000-0000-0000-00000000000a', 'new1@test.invalid');
    raise exception 'FAIL: stranger added member';
  exception when raise_exception then if sqlerrm not like 'Only the owner or admin%' then raise; end if; end;
end $$;
reset role;
select 'PASS' as result;
rollback;
