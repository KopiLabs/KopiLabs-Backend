-- bot_log_thread_event / thread_events: each event is a new row (history kept); only a parent of that business;
-- unknown events, long reasons and a staff chat on anything but resumed are refused and write nothing; another
-- business's parent is refused; deleting the parent removes its events; browser roles can neither call the
-- function nor read or write the table. Rolls back; "PASS" = all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.contacts(id, workspace_id, kind, name, channel, chat_id) values
  ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mrs Lee', 'telegram', '111'),
  ('20000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'student', 'Ben', null, null),
  ('20000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'parent', 'Mr Tan', 'telegram', '111');

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        pa uuid := '20000000-0000-0000-0000-0000000000a1'; sa uuid := '20000000-0000-0000-0000-0000000000a2';
        pb uuid := '20000000-0000-0000-0000-0000000000b1';
        e1 uuid; e2 uuid; n int; r record;
begin
  -- Two handoffs and their ends: every event its own row, in order, with what was given.
  e1 := public.bot_log_thread_event(wa, pa, 'handed_off', 'button');
  perform public.bot_log_thread_event(wa, pa, 'resumed', null, '901');
  e2 := public.bot_log_thread_event(wa, pa, 'handed_off', 'unmatched');
  perform public.bot_log_thread_event(wa, pa, 'parent_ended');
  perform public.bot_log_thread_event(wa, pa, 'no_staff', 'data_request');
  perform public.bot_log_thread_event(wa, pa, 'send_failed', 'button');
  perform public.bot_log_thread_event(wa, pa, 'stuck', '');
  if e1 = e2 then raise exception 'FAIL: one row for two events'; end if;
  select count(*) into n from public.thread_events where workspace_id = wa and contact_id = pa;
  if n <> 7 then raise exception 'FAIL: % events, expected 7', n; end if;
  select * into r from public.thread_events where id = e1;
  if r.event <> 'handed_off' or r.reason <> 'button' or r.staff_chat is not null or r.created_at is null
    then raise exception 'FAIL: first event %', r; end if;
  if (select staff_chat from public.thread_events where event = 'resumed' and contact_id = pa) <> '901'
    then raise exception 'FAIL: resumed without its staff chat'; end if;
  if (select reason from public.thread_events where event = 'stuck' and contact_id = pa) is not null
    then raise exception 'FAIL: an empty reason should be null'; end if;

  -- Refused, and nothing written: a student, another business's parent, an unknown id, a made-up event,
  -- a long reason, a staff chat on an event that isn't resumed.
  select count(*) into n from public.thread_events;
  begin perform public.bot_log_thread_event(wa, sa, 'handed_off', 'button');
        raise exception 'FAIL: a student was logged';
  exception when others then if sqlerrm <> 'Unknown contact' then raise; end if; end;
  begin perform public.bot_log_thread_event(wa, pb, 'handed_off', 'button');
        raise exception 'FAIL: B''s parent logged under A';
  exception when others then if sqlerrm <> 'Unknown contact' then raise; end if; end;
  begin perform public.bot_log_thread_event(wb, pa, 'handed_off', 'button');
        raise exception 'FAIL: A''s parent logged under B';
  exception when others then if sqlerrm <> 'Unknown contact' then raise; end if; end;
  begin perform public.bot_log_thread_event(wa, gen_random_uuid(), 'handed_off');
        raise exception 'FAIL: an unknown contact was logged';
  exception when others then if sqlerrm <> 'Unknown contact' then raise; end if; end;
  begin perform public.bot_log_thread_event(wa, pa, 'deleted_everything');
        raise exception 'FAIL: a made-up event was logged';
  exception when others then if sqlerrm <> 'Unknown event' then raise; end if; end;
  begin perform public.bot_log_thread_event(wa, pa, null);
        raise exception 'FAIL: no event was logged';
  exception when others then if sqlerrm <> 'Unknown event' then raise; end if; end;
  begin perform public.bot_log_thread_event(wa, pa, 'handed_off', repeat('x', 51));
        raise exception 'FAIL: a long reason was logged';
  exception when others then if sqlerrm <> 'Reason too long' then raise; end if; end;
  begin perform public.bot_log_thread_event(wa, pa, 'handed_off', 'button', '901');
        raise exception 'FAIL: a staff chat on handed_off';
  exception when others then if sqlerrm <> 'Staff chat only for resumed' then raise; end if; end;
  if (select count(*) from public.thread_events) <> n then raise exception 'FAIL: a refused call wrote a row'; end if;

  -- B's own parent: B's rows only, A's untouched.
  perform public.bot_log_thread_event(wb, pb, 'handed_off', 'button');
  if (select count(*) from public.thread_events where workspace_id = wb) <> 1 then raise exception 'FAIL: B'; end if;
  if (select count(*) from public.thread_events where workspace_id = wa) <> 7 then raise exception 'FAIL: A changed'; end if;
end $$;
reset role;

-- Deleting a parent removes their events (nothing left pointing at a gone contact).
delete from public.contacts where id = '20000000-0000-0000-0000-0000000000a1';
do $$ begin
  if exists (select 1 from public.thread_events where contact_id = '20000000-0000-0000-0000-0000000000a1')
    then raise exception 'FAIL: events outlived their parent'; end if;
end $$;

-- Browser roles: can't call the function, and can't read or write the table.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
insert into public.members(workspace_id, user_id, role) values      -- even B's owner
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000a1', 'owner');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.bot_log_thread_event('10000000-0000-0000-0000-00000000000b',
                                            '20000000-0000-0000-0000-0000000000b1', 'handed_off');
        raise exception 'FAIL: signed-in user called bot_log_thread_event';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.thread_events;
        raise exception 'FAIL: signed-in user read thread_events';
  exception when insufficient_privilege then null; end;
  begin insert into public.thread_events(workspace_id, contact_id, event)
          values ('10000000-0000-0000-0000-00000000000b', '20000000-0000-0000-0000-0000000000b1', 'handed_off');
        raise exception 'FAIL: signed-in user wrote thread_events';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
  begin perform public.bot_log_thread_event('10000000-0000-0000-0000-00000000000b',
                                            '20000000-0000-0000-0000-0000000000b1', 'handed_off');
        raise exception 'FAIL: anon called bot_log_thread_event';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.thread_events;
        raise exception 'FAIL: anon read thread_events';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
