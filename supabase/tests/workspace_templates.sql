-- create_workspace templates. Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000e1', 'founder@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e1"}';
do $$ declare t uuid; s uuid; c uuid; solo uuid; begin
  t := public.create_workspace('Tuition Co', 'business', 'tuition');
  s := public.create_workspace('Salon Co',   'business', 'salon');
  c := public.create_workspace('Clinic Co',  'business', 'clinic');

  if (select labels->>'provider' from public.workspaces where id = t) <> 'Tutor'        then raise exception 'FAIL: tuition label'; end if;
  if (select labels->>'booking'  from public.workspaces where id = s) <> 'Appointment'  then raise exception 'FAIL: salon label'; end if;
  if (select labels->>'contact'  from public.workspaces where id = c) <> 'Patient'      then raise exception 'FAIL: clinic label'; end if;

  if (select count(*) from public.services where workspace_id = t) <> 4 then raise exception 'FAIL: tuition services'; end if;
  if (select count(*) from public.services where workspace_id = s) <> 3 then raise exception 'FAIL: salon services'; end if;
  if (select count(*) from public.services where workspace_id = c) <> 3 then raise exception 'FAIL: clinic services'; end if;
  if (select count(*) from public.subjects where workspace_id = t) <> 4 then raise exception 'FAIL: tuition subjects'; end if;
  if (select count(*) from public.subjects where workspace_id = s) <> 0 then raise exception 'FAIL: salon should have no subjects'; end if;
  if (select count(*) from public.providers where workspace_id = t) <> 0 then raise exception 'FAIL: business should start with no providers'; end if;

  -- Solo: owner + provider, and the provider offers every starter service.
  solo := public.create_workspace('Solo Salon', 'solo', 'salon');
  if (select count(*) from public.providers where workspace_id = solo) <> 1 then raise exception 'FAIL: solo provider'; end if;
  if (select count(*) from public.provider_services ps join public.providers p on p.id = ps.provider_id where p.workspace_id = solo) <> 3
    then raise exception 'FAIL: solo provider services'; end if;

  begin
    perform public.create_workspace('Bad', 'business', 'bakery');
    raise exception 'FAIL: unknown template accepted';
  exception when raise_exception then if sqlerrm not like 'Unknown type%' then raise; end if; end;
end $$;
reset role;
select 'PASS' as result;
rollback;
