-- bot_list_students: a parent's children by name, only that parent's, only that business's; empty when none;
-- level_set_at = the latest of created_at, an audited level change and custom.level_set_at (not any change);
-- browser roles can't call it. Rolls back; "PASS" = all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.contacts(id, workspace_id, kind, name) values
  ('30000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mrs Lee'),
  ('30000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mr Tan'),
  ('30000000-0000-0000-0000-0000000000a3', '10000000-0000-0000-0000-00000000000a', 'parent', 'Ms Ng'),
  ('30000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'parent', 'Mrs Lee (B)');
insert into public.contacts(id, workspace_id, kind, name, parent_id, level) values
  ('40000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'student', 'Chloe', '30000000-0000-0000-0000-0000000000a1', 'P3'),
  ('40000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'student', 'ben',   '30000000-0000-0000-0000-0000000000a1', 'P5'),
  ('40000000-0000-0000-0000-0000000000a3', '10000000-0000-0000-0000-00000000000a', 'student', 'Dan',   '30000000-0000-0000-0000-0000000000a2', 'S1'),
  ('40000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'student', 'Eve',   '30000000-0000-0000-0000-0000000000b1', 'P4');
update public.contacts set created_at = '2025-06-01 10:00+08' where kind = 'student';
-- a child row in B that points at A's parent (should never happen; still must not leak across businesses)
insert into public.contacts(id, workspace_id, kind, name, parent_id, level) values
  ('40000000-0000-0000-0000-0000000000b2', '10000000-0000-0000-0000-00000000000b', 'student', 'Zed', '30000000-0000-0000-0000-0000000000a1', 'P6');

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        lee uuid := '30000000-0000-0000-0000-0000000000a1'; tan uuid := '30000000-0000-0000-0000-0000000000a2';
        ng uuid := '30000000-0000-0000-0000-0000000000a3'; leeb uuid := '30000000-0000-0000-0000-0000000000b1';
        got text;
begin
  -- The right children, with levels, by name (case ignored).
  select string_agg(name || ':' || level, ',' order by ord) into got
    from (select name, level, row_number() over () ord from public.bot_list_students(wa, lee)) x;
  if got is distinct from 'ben:P5,Chloe:P3' then raise exception 'FAIL: Mrs Lee''s children: %', got; end if;
  -- Another parent's children are not returned.
  select string_agg(name, ',') into got from public.bot_list_students(wa, tan);
  if got is distinct from 'Dan' then raise exception 'FAIL: Mr Tan''s children: %', got; end if;
  -- Another business: A's parent asked in B gives nothing; B's parent asked in A gives nothing.
  if exists (select 1 from public.bot_list_students(wb, lee)) then raise exception 'FAIL: A''s parent listed in B'; end if;
  if exists (select 1 from public.bot_list_students(wa, leeb)) then raise exception 'FAIL: B''s parent listed in A'; end if;
  select string_agg(name, ',') into got from public.bot_list_students(wb, leeb);
  if got is distinct from 'Eve' then raise exception 'FAIL: B''s own children: %', got; end if;
  -- Empty when none: a parent with no children, an unknown id, a student id.
  if exists (select 1 from public.bot_list_students(wa, ng)) then raise exception 'FAIL: childless parent not empty'; end if;
  if exists (select 1 from public.bot_list_students(wa, gen_random_uuid())) then raise exception 'FAIL: unknown contact not empty'; end if;
  if exists (select 1 from public.bot_list_students(wa, '40000000-0000-0000-0000-0000000000a1')) then raise exception 'FAIL: a student id listed children'; end if;
end $$;
reset role;

-- level_set_at. Inside one transaction now() doesn't move, so the records were created in 2025 (above).
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; lee uuid := '30000000-0000-0000-0000-0000000000a1';
        tan uuid := '30000000-0000-0000-0000-0000000000a2';
        ben uuid := '40000000-0000-0000-0000-0000000000a2'; chloe uuid := '40000000-0000-0000-0000-0000000000a1';
        dan uuid := '40000000-0000-0000-0000-0000000000a3'; t timestamptz;
begin
  -- untouched: when the record was made
  select level_set_at into t from public.bot_list_students(wa, lee) where id = ben;
  if t is distinct from '2025-06-01 10:00+08'::timestamptz then raise exception 'FAIL: untouched level_set_at %', t; end if;
  -- another field changed (a note): not a level change, unlike updated_at
  update public.contacts set notes = 'likes maths' where id = ben;
  select level_set_at into t from public.bot_list_students(wa, lee) where id = ben;
  if t is distinct from '2025-06-01 10:00+08'::timestamptz then raise exception 'FAIL: a note moved level_set_at %', t; end if;
  -- the level changed (staff or bot): that time
  update public.contacts set level = 'P6' where id = ben;
  select level_set_at into t from public.bot_list_students(wa, lee) where id = ben;
  if t is distinct from now() then raise exception 'FAIL: a level change not seen %', t; end if;
  -- confirmed unchanged (custom.level_set_at): that time; a later one wins over created_at
  update public.contacts set custom = custom || '{"level_set_at": "2026-01-05T09:00:00+08:00"}' where id = chloe;
  select level_set_at into t from public.bot_list_students(wa, lee) where id = chloe;
  if t is distinct from '2026-01-05 09:00+08'::timestamptz then raise exception 'FAIL: custom level_set_at %', t; end if;
  -- a custom value that isn't a time is ignored, never an error
  update public.contacts set custom = custom || '{"level_set_at": "soon"}' where id = dan;
  select level_set_at into t from public.bot_list_students(wa, tan) where id = dan;
  if t is distinct from '2025-06-01 10:00+08'::timestamptz then raise exception 'FAIL: bad custom value %', t; end if;
end $$;
set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$ begin
  if (select count(*) from public.bot_list_students('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-0000000000a1')
       where level_set_at is null) > 0 then raise exception 'FAIL: level_set_at missing'; end if;
end $$;
reset role;

-- Browser roles cannot call it.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.bot_list_students('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-0000000000a1');
        raise exception 'FAIL: signed-in user called bot_list_students';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
  begin perform public.bot_list_students('10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-0000000000a1');
        raise exception 'FAIL: anon called bot_list_students';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
