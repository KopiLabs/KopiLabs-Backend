-- bot_set_student_level: saves the level (and custom.level_set_at) for that parent's own child only, in that business
-- only; refuses an empty level and a parent who hasn't agreed; the change is in audit_log; browser roles can't call
-- it. Rolls back; "PASS" = all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.contacts(id, workspace_id, kind, name, consent_at) values
  ('30000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mrs Lee', now()),
  ('30000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mr Tan', now()),
  ('30000000-0000-0000-0000-0000000000a3', '10000000-0000-0000-0000-00000000000a', 'parent', 'Parent', null),
  ('30000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'parent', 'Mrs Lee (B)', now());
insert into public.contacts(id, workspace_id, kind, name, parent_id, level, custom) values
  ('40000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'student', 'Ben', '30000000-0000-0000-0000-0000000000a1', 'P5', '{"note": "kept"}'),
  ('40000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'student', 'Dan', '30000000-0000-0000-0000-0000000000a2', 'S1', '{}'),
  ('40000000-0000-0000-0000-0000000000a3', '10000000-0000-0000-0000-00000000000a', 'student', 'Kit', '30000000-0000-0000-0000-0000000000a3', 'P1', '{}'),
  ('40000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'student', 'Eve', '30000000-0000-0000-0000-0000000000b1', 'P4', '{}');

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        lee uuid := '30000000-0000-0000-0000-0000000000a1'; tan uuid := '30000000-0000-0000-0000-0000000000a2';
        nobody uuid := '30000000-0000-0000-0000-0000000000a3'; leeb uuid := '30000000-0000-0000-0000-0000000000b1';
        ben uuid := '40000000-0000-0000-0000-0000000000a1'; dan uuid := '40000000-0000-0000-0000-0000000000a2';
        kit uuid := '40000000-0000-0000-0000-0000000000a3'; eve uuid := '40000000-0000-0000-0000-0000000000b1';
        r text;
begin
  -- Their own child: saved, trimmed, with the time; other custom values kept.
  r := public.bot_set_student_level(wa, lee, ben, '  P6 ');
  if r <> 'saved' then raise exception 'FAIL: own child not saved: %', r; end if;
  if (select level from public.contacts where id = ben) <> 'P6' then raise exception 'FAIL: level not saved'; end if;
  if (select (custom->>'level_set_at')::timestamptz from public.contacts where id = ben) is distinct from now()
    then raise exception 'FAIL: level_set_at not saved'; end if;
  if (select custom->>'note' from public.contacts where id = ben) is distinct from 'kept' then raise exception 'FAIL: custom overwritten'; end if;
  -- The same level again (a parent saying "still right"): saved, the time written again.
  if public.bot_set_student_level(wa, lee, ben, 'P6') <> 'saved' then raise exception 'FAIL: confirm not saved'; end if;
  -- Another parent's child, another business, a parent id as the student, an unknown id: not_found, nothing changes.
  if public.bot_set_student_level(wa, lee, dan, 'S2') <> 'not_found' then raise exception 'FAIL: another parent''s child'; end if;
  if (select level from public.contacts where id = dan) <> 'S1' then raise exception 'FAIL: another parent''s child changed'; end if;
  if public.bot_set_student_level(wb, lee, ben, 'P4') <> 'not_found' then raise exception 'FAIL: A''s child via B'; end if;
  if public.bot_set_student_level(wa, leeb, eve, 'P5') <> 'not_found' then raise exception 'FAIL: B''s parent in A'; end if;
  if (select level from public.contacts where id = eve) <> 'P4' then raise exception 'FAIL: B''s child changed'; end if;
  if public.bot_set_student_level(wa, lee, tan, 'P3') <> 'not_found' then raise exception 'FAIL: a parent as the student'; end if;
  if public.bot_set_student_level(wa, lee, gen_random_uuid(), 'P3') <> 'not_found' then raise exception 'FAIL: unknown student'; end if;
  if public.bot_set_student_level(wa, gen_random_uuid(), ben, 'P3') <> 'not_found' then raise exception 'FAIL: unknown parent'; end if;
  -- Refused: an empty or overlong level, a parent who hasn't agreed.
  begin perform public.bot_set_student_level(wa, lee, ben, '  '); raise exception 'FAIL: empty level saved';
  exception when raise_exception then if sqlerrm <> 'Level is required' then raise; end if; end;
  begin perform public.bot_set_student_level(wa, lee, ben, repeat('x', 41)); raise exception 'FAIL: long level saved';
  exception when raise_exception then if sqlerrm <> 'Level is required' then raise; end if; end;
  begin perform public.bot_set_student_level(wa, nobody, kit, 'P2'); raise exception 'FAIL: no consent saved';
  exception when raise_exception then if sqlerrm <> 'Consent is required' then raise; end if; end;
  if (select level from public.contacts where id = kit) <> 'P1' then raise exception 'FAIL: no-consent child changed'; end if;
  if (select level from public.contacts where id = ben) <> 'P6' then raise exception 'FAIL: refused call changed the level'; end if;
end $$;
reset role;

-- The change is in the audit trail (field names only, our server as the actor).
do $$ begin
  if not exists (select 1 from public.audit_log where table_name = 'contacts' and row_id = '40000000-0000-0000-0000-0000000000a1'
                   and action = 'update' and 'level' = any (changed) and actor is null)
    then raise exception 'FAIL: level change not audited'; end if;
end $$;

-- Browser roles cannot call it.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.bot_set_student_level('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-0000000000a1',
                                             '40000000-0000-0000-0000-0000000000a1', 'P3');
        raise exception 'FAIL: signed-in user called bot_set_student_level';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
  begin perform public.bot_set_student_level('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-0000000000a1',
                                             '40000000-0000-0000-0000-0000000000a1', 'P3');
        raise exception 'FAIL: anon called bot_set_student_level';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
