-- Business types beyond tuition: design and general start with their own words and no sample services,
-- tuition keeps its words (now stored as labels), unknown types are refused. Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'a@test.test');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';

do $$
declare d uuid; g uuid; t uuid; s uuid;
begin
  d := public.create_workspace('Studio D', 'business', 'design');
  g := public.create_workspace('Gen Co', 'business', 'general');
  t := public.create_workspace('Bright', 'business', 'tuition');
  s := public.create_workspace('Solo Tutor', 'solo', 'tuition');

  if (select labels->>'provider' from public.workspaces where id = d) <> 'Designer'
     or (select labels->>'booking' from public.workspaces where id = d) <> 'Consultation' then raise exception 'FAIL: design words'; end if;
  if (select labels->>'provider' from public.workspaces where id = g) <> 'Team member' then raise exception 'FAIL: general words'; end if;
  if exists (select 1 from public.services where workspace_id in (d, g)) then raise exception 'FAIL: sample services on a non-tuition type'; end if;
  if exists (select 1 from public.subjects where workspace_id in (d, g)) then raise exception 'FAIL: tuition subjects on another type'; end if;
  if (select labels->>'group' from public.workspaces where id = t) <> 'Families' or (select labels->>'guardian' from public.workspaces where id = t) <> 'Parent'
    then raise exception 'FAIL: tuition words'; end if;
  if not exists (select 1 from public.services where workspace_id = t and name = 'Trial class') then raise exception 'FAIL: tuition starter services'; end if;
  begin perform public.create_workspace('X', 'business', 'plumber'); raise exception 'FAIL: unknown type accepted';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;

reset role;
select 'PASS' as result;
rollback;
