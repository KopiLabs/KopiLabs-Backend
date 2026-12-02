-- Independent tutor profiles: only the owner edits, listing rules (profile complete; ID check if teaching minors), the tutor cannot
-- verify themselves, public reads show nothing private, directory shows listed tutors only. Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'tutor@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'stranger@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a3', 'owner@test.invalid');
insert into public.workspaces(id, name, slug, type) values ('10000000-0000-0000-0000-00000000000b', 'Biz', 'biz-b', 'business');
insert into public.members(workspace_id, user_id, role) values ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000a3', 'owner');

-- The tutor signs up for free: a solo workspace. A second tutor and a stranger exist too.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
create temp table ids(k text, v uuid);
grant all on ids to public;
insert into ids select 'w1', public.create_workspace('Mr Lim Maths', 'solo', 'tuition');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
insert into ids select 'w2', public.create_workspace('Ms Ong Piano', 'solo', 'tuition');

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$
declare w1 uuid := (select v from ids where k = 'w1'); w2 uuid := (select v from ids where k = 'w2');
begin
  -- Not listable with an empty profile, even by editing the column directly.
  begin update public.workspaces set listed = true where id = w1; raise exception 'FAIL: listed with no profile';
  exception when raise_exception then if sqlerrm not like 'Finish your profile%' then raise; end if; end;

  -- Validation.
  begin perform public.save_tutor_profile(w1, 'h', '', array['Maths'], array['Kindergarten'], '{}', false, true, 5000, 3, true); raise exception 'FAIL: unknown level accepted';
  exception when check_violation then null; end;
  begin perform public.save_tutor_profile(w1, 'h', '', array['Maths'], array['Primary'], '{}', false, true, -1, 3, true); raise exception 'FAIL: negative rate accepted';
  exception when check_violation then null; end;
  perform public.save_tutor_profile(w1, repeat('x', 150), '', '{}', '{}', '{}', false, true, 0, 0, true);      -- long text is trimmed, not stored whole
  if (select length(headline) from public.tutor_profiles where workspace_id = w1) <> 100 then raise exception 'FAIL: headline not trimmed'; end if;

  -- Someone else's workspace is refused (signed-in tutor 1 -> tutor 2's workspace).
  begin perform public.save_tutor_profile(w2, 'Hacked', '', array['Piano'], array['Primary'], '{}', false, true, 5000, 3, false); raise exception 'FAIL: edited another tutor';
  exception when raise_exception then if sqlerrm <> 'Not allowed' then raise; end if; end;

  -- A university-level tutor (no minors) can list as soon as the profile is complete, no ID check needed.
  perform public.save_tutor_profile(w1, '  NUS Maths tutor  ', 'Year 3 maths student', array['Calculus', 'calculus ', 'Linear Algebra'], array['University', 'JC / A-level'],
                                    array['Clementi'], true, false, 6000, 2, false);
  if (select headline || '|' || cardinality(subjects) from public.tutor_profiles where workspace_id = w1) <> 'NUS Maths tutor|3' then
    -- 'Calculus' and 'calculus ' are different strings after trim (case differs); both kept, so 3 is expected.
    raise exception 'FAIL: profile content/clean-up';
  end if;
  update public.workspaces set listed = true where id = w1;
  if not (select listed from public.workspaces where id = w1) then raise exception 'FAIL: complete non-minor profile not listable'; end if;

  -- Switching to "I teach minors" without a verified check unlists them straight away.
  perform public.save_tutor_profile(w1, 'NUS Maths tutor', '', array['Calculus'], array['Secondary', 'JC / A-level'], array['Clementi'], true, true, 6000, 2, true);
  if (select listed from public.workspaces where id = w1) then raise exception 'FAIL: minors tutor stayed listed without a check'; end if;
  begin update public.workspaces set listed = true where id = w1; raise exception 'FAIL: unverified minors tutor listed';
  exception when raise_exception then if sqlerrm not like 'Finish your profile%' then raise; end if; end;

  -- The tutor can request the check but cannot grant it to themselves, by function or by table.
  if public.request_id_check(w1) <> 'pending' then raise exception 'FAIL: request check'; end if;
  begin perform public.admin_set_id_check((select provider_id from public.tutor_profiles where workspace_id = w1), 'verified'); raise exception 'FAIL: tutor verified themselves';
  exception when insufficient_privilege then null; end;
  begin update public.tutor_profiles set id_check_status = 'verified' where workspace_id = w1; raise exception 'FAIL: tutor wrote the table';
  exception when insufficient_privilege then null; end;
  if (select count(*) from public.tutor_profiles) <> 1 then raise exception 'FAIL: tutor sees other profiles'; end if;
end $$;

-- A stranger and a business owner cannot touch tutor 1's profile.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a3"}';
do $$
declare w1 uuid := (select v from ids where k = 'w1');
begin
  if exists (select 1 from public.tutor_profiles where workspace_id = w1) then raise exception 'FAIL: outsider read a profile'; end if;
  begin perform public.save_tutor_profile(w1, 'x', '', '{}', '{}', '{}', false, true, 0, 0, true); raise exception 'FAIL: outsider saved a profile';
  exception when raise_exception then if sqlerrm <> 'Not allowed' then raise; end if; end;
  begin perform public.save_tutor_profile('10000000-0000-0000-0000-00000000000b', 'x', '', '{}', '{}', '{}', false, true, 0, 0, true); raise exception 'FAIL: business workspace got a tutor profile';
  exception when raise_exception then if sqlerrm <> 'Not allowed' then raise; end if; end;
end $$;
reset role;

-- Platform owner verifies; the tutor can list; a later rejection unlists again.
set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare w1 uuid := (select v from ids where k = 'w1'); p1 uuid; r record;
begin
  select provider_id into p1 from public.tutor_profiles where workspace_id = w1;
  begin perform public.admin_set_id_check(p1, 'maybe'); raise exception 'FAIL: unknown status accepted';
  exception when raise_exception then if sqlerrm <> 'Unknown status' then raise; end if; end;
  perform public.admin_set_id_check(p1, 'verified');
  if (select id_check_status from public.tutor_profiles where provider_id = p1) <> 'verified' then raise exception 'FAIL: verify'; end if;
  update public.workspaces set listed = true where id = w1;
  if not (select listed from public.workspaces where id = w1) then raise exception 'FAIL: verified tutor cannot list'; end if;

  -- Public reads: only safe fields, directory shows listed tutors only, filters work.
  select * into r from public.web_get_tutor(upper((select slug from public.workspaces where id = w1)) || ' ');   -- case and spaces do not matter
  if r.name <> 'Mr Lim Maths' or r.headline <> 'NUS Maths tutor' or not r.id_verified or not r.listed or r.rate_cents <> 6000 then raise exception 'FAIL: web_get_tutor'; end if;
  if exists (select 1 from public.web_get_tutor((select slug from public.workspaces where type = 'business' limit 1))) then raise exception 'FAIL: business returned as a tutor'; end if;
  if (select count(*) from public.web_list_tutors()) <> 1 then raise exception 'FAIL: directory count (second tutor has no profile and is unlisted)'; end if;
  if (select count(*) from public.web_list_tutors('calc')) <> 1 or (select count(*) from public.web_list_tutors('piano')) <> 0 then raise exception 'FAIL: subject filter'; end if;
  if (select count(*) from public.web_list_tutors(null, 'Secondary')) <> 1 or (select count(*) from public.web_list_tutors(null, 'Primary')) <> 0 then raise exception 'FAIL: level filter'; end if;
  if (select count(*) from public.web_list_tutors(null, null, 0)) <> 1 then raise exception 'FAIL: limit floor'; end if;

  perform public.admin_set_id_check(p1, 'rejected');
  if (select listed from public.workspaces where id = w1) then raise exception 'FAIL: rejected tutor stayed listed'; end if;
  if exists (select 1 from public.web_list_tutors()) then raise exception 'FAIL: rejected tutor in directory'; end if;
  begin perform public.admin_set_id_check(gen_random_uuid(), 'verified'); raise exception 'FAIL: unknown tutor accepted';
  exception when raise_exception then if sqlerrm <> 'Unknown tutor' then raise; end if; end;
end $$;
reset role;

-- Browser roles cannot call the public/admin functions.
set local role anon;
do $$ begin
  begin perform * from public.web_list_tutors(); raise exception 'FAIL: anon read directory';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
