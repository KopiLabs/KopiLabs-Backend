-- bot_hosting: claims (an alert is leased to one caller; a reminder is claimed once), the bot's notes per chat
-- (get / put with version / delete / expiry / size), updates held while handled (a resend in the hold dropped,
-- after it handled again, never once done), the sweep, the wake-ups (nothing sent
-- without Vault values; one request per insert statement with them; an insert never fails because of it), the
-- cron jobs and their history cleanup, and browser roles can't call any of it. Rolls back; "PASS" = all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'PA');
insert into public.bookings(id, workspace_id, provider_id, student_name, start_at, end_at, created_at) values
  ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000a',
   'k', now() + interval '20 hours', now() + interval '21 hours', now() - interval '3 days');
insert into public.channels(id, workspace_id, type, external_id, status) values
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'telegram', '1001', 'active');
insert into public.chat_links(workspace_id, channel_id, chat_id, role, provider_id) values
  ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000001', '-500', 'admin', null),
  ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000001', '222', 'tutor',
   '20000000-0000-0000-0000-00000000000a'),   -- the booking's tutor, two chats: two reminder recipients
  ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000001', '223', 'tutor',
   '20000000-0000-0000-0000-00000000000a');

do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        n int; v int; v2 int; s jsonb; ok boolean; before bigint;
begin
  delete from public.notifications;   -- the booking above wrote its own alert

  -- No Vault values: inserting an alert sends nothing and doesn't fail.
  select count(*) into before from net.http_request_queue;
  insert into public.notifications(workspace_id, audience, kind) values (wa, 'admin', 'booking_created');
  if (select count(*) from net.http_request_queue) <> before then raise exception 'FAIL: sent without Vault values'; end if;

  -- With them: one wake-up per insert statement (two rows, one request), with the secret header.
  perform vault.create_secret('https://bot.example', 'kopi_bot_base_url');
  perform vault.create_secret('test-secret-0123', 'kopi_bot_secret');
  select count(*) into before from net.http_request_queue;
  insert into public.notifications(workspace_id, audience, kind) values (wa, 'admin', 'booking_created'), (wa, 'admin', 'booking_cancelled');
  if (select count(*) from net.http_request_queue) <> before + 1 then raise exception 'FAIL: not one wake-up per statement'; end if;
  if not exists (select 1 from net.http_request_queue q where q.url = 'https://bot.example/api/alerts'
                 and q.headers->>'X-Kopi-Secret' = 'test-secret-0123') then
    raise exception 'FAIL: wake-up address or secret';
  end if;
  if public._bot_ping('/api/tick') is null then raise exception 'FAIL: tick ping not sent'; end if;

  -- Claims: the first caller gets the three alerts, a second caller in the lease gets none.
  select count(distinct notification_id) into n from public.bot_claim_notifications(50, 120);
  if n <> 3 then raise exception 'FAIL: first claim got %', n; end if;
  select count(*) into n from public.bot_claim_notifications(50, 120);
  if n <> 0 then raise exception 'FAIL: second claim got %', n; end if;
  -- After the lease, an undelivered alert comes back; a delivered one never does.
  update public.notifications set claimed_at = now() - interval '10 minutes';
  perform public.bot_mark_delivered(array(select id from public.notifications where kind = 'booking_cancelled'));
  select count(distinct notification_id) into n from public.bot_claim_notifications(50, 120);
  if n <> 2 then raise exception 'FAIL: after lease got %', n; end if;
  -- The old polling call still works as before.
  select count(distinct notification_id) into n from public.bot_pending_notifications(50);
  if n <> 2 then raise exception 'FAIL: bot_pending_notifications changed (%)', n; end if;

  -- Reminders, per recipient: the booking is 20 h away, so 24 h is due for both tutor chats (222 and 223).
  select count(*) into n from public.bot_due_reminder_targets() where booking_id = '30000000-0000-0000-0000-000000000001' and hours = 24;
  if n <> 2 then raise exception 'FAIL: test setup: % recipients due', n; end if;
  if not public.bot_claim_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '222') then
    raise exception 'FAIL: first claim of 222';
  end if;
  if public.bot_claim_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '222') then
    raise exception 'FAIL: 222 claimed twice';
  end if;
  if public.bot_claim_reminder('30000000-0000-0000-0000-0000000000ff', 24, '40000000-0000-0000-0000-000000000001', '222') then
    raise exception 'FAIL: claimed an unknown booking';
  end if;
  -- Only 223 is still due, and the booking isn't marked yet.
  if (select array_agg(chat_id) from public.bot_due_reminder_targets() where booking_id = '30000000-0000-0000-0000-000000000001') <> '{223}' then
    raise exception 'FAIL: due after claiming 222';
  end if;
  if (select reminded from public.bookings where id = '30000000-0000-0000-0000-000000000001') <> '{}' then raise exception 'FAIL: marked too early'; end if;
  -- 223's send never reached Telegram: released, still due, the tutor at 222 not offered again.
  perform public.bot_claim_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '223');
  if not public.bot_release_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '223') then
    raise exception 'FAIL: release 223';
  end if;
  if public.bot_release_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '223') then
    raise exception 'FAIL: released twice';
  end if;
  if (select array_agg(chat_id) from public.bot_due_reminder_targets() where booking_id = '30000000-0000-0000-0000-000000000001') <> '{223}' then
    raise exception 'FAIL: due after the release';
  end if;
  -- Retried and claimed: every recipient claimed, so the next due call marks the booking and lists nothing.
  perform public.bot_claim_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '223');
  if exists (select 1 from public.bot_due_reminder_targets() where booking_id = '30000000-0000-0000-0000-000000000001') then
    raise exception 'FAIL: still due with every recipient claimed';
  end if;
  if (select reminded from public.bookings where id = '30000000-0000-0000-0000-000000000001') <> '{24}' then
    raise exception 'FAIL: not marked once all claimed';
  end if;
  -- A release after the booking was marked takes the mark off again, and only that recipient comes back.
  perform public.bot_release_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '223');
  if (select reminded from public.bookings where id = '30000000-0000-0000-0000-000000000001') <> '{}' then
    raise exception 'FAIL: mark kept after a release';
  end if;
  if (select array_agg(chat_id) from public.bot_due_reminder_targets() where booking_id = '30000000-0000-0000-0000-000000000001') <> '{223}' then
    raise exception 'FAIL: due after a late release';
  end if;
  -- A smaller hour reminded before stays (only p_hours and larger come off).
  perform public.bot_claim_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '223');
  update public.bookings set reminded = '{2,24}' where id = '30000000-0000-0000-0000-000000000001';
  perform public.bot_release_reminder('30000000-0000-0000-0000-000000000001', 24, '40000000-0000-0000-0000-000000000001', '223');
  if (select reminded from public.bookings where id = '30000000-0000-0000-0000-000000000001') <> '{2}' then
    raise exception 'FAIL: release took a smaller hour';
  end if;
  -- The old polling call is unchanged: it still lists both recipients' booking for its own way of working.
  update public.bookings set reminded = '{}' where id = '30000000-0000-0000-0000-000000000001';
  select count(*) into n from public.bot_due_reminders() where booking_id = '30000000-0000-0000-0000-000000000001';
  if n <> 2 then raise exception 'FAIL: bot_due_reminders changed (%)', n; end if;

  -- Notes: new, read back, saved at the right version only, never seen from another business.
  v := public.bot_session_put(wa, 'telegram:111', 'telegram', '111', '{"step":"time"}', now() + interval '30 minutes');
  if v is distinct from 1 then raise exception 'FAIL: new notes version %', v; end if;
  if public.bot_session_put(wa, 'telegram:111', 'telegram', '111', '{"step":"x"}', now() + interval '30 minutes') is not null then
    raise exception 'FAIL: new notes over live ones';
  end if;
  select state_data into s from public.bot_session_get(wa, 'telegram:111');
  if s->>'step' is distinct from 'time' then raise exception 'FAIL: read back %', s; end if;
  if exists (select 1 from public.bot_session_get(wb, 'telegram:111')) then raise exception 'FAIL: other business sees notes'; end if;
  v2 := public.bot_session_put(wa, 'telegram:111', 'telegram', '111', '{"step":"confirm"}', now() + interval '30 minutes', v);
  if v2 is distinct from 2 then raise exception 'FAIL: update version %', v2; end if;
  if public.bot_session_put(wa, 'telegram:111', 'telegram', '111', '{"step":"stale"}', now() + interval '30 minutes', v) is not null then
    raise exception 'FAIL: a stale version saved';
  end if;
  select state_data into s from public.bot_session_get(wa, 'telegram:111');
  if s->>'step' is distinct from 'confirm' then raise exception 'FAIL: stale write changed notes'; end if;

  -- Expiry and size limits.
  begin
    perform public.bot_session_put(wa, 'telegram:112', 'telegram', '112', '{}', now() + interval '2 days');
    raise exception 'FAIL: expiry over a day accepted';
  exception when raise_exception then
    if sqlerrm <> 'Expiry must be within a day' then raise; end if;
  end;
  begin
    perform public.bot_session_put(wa, 'telegram:112', 'telegram', '112', jsonb_build_object('x', repeat('a', 17000)), now() + interval '1 hour');
    raise exception 'FAIL: 17 kB notes accepted';
  exception when raise_exception then
    if sqlerrm <> 'Notes too large' then raise; end if;
  end;

  -- Expired notes are not read and may be replaced as new.
  update public.bot_sessions set expires_at = now() - interval '1 second' where key = 'telegram:111';
  if exists (select 1 from public.bot_session_get(wa, 'telegram:111')) then raise exception 'FAIL: expired notes read'; end if;
  v := public.bot_session_put(wa, 'telegram:111', 'telegram', '111', '{"step":"new"}', now() + interval '30 minutes');
  if v is distinct from 3 then raise exception 'FAIL: replacing expired notes gave %', v; end if;

  -- Delete: wrong version keeps them, right version deletes, a second delete finds nothing.
  if public.bot_session_delete(wa, 'telegram:111', 1) then raise exception 'FAIL: deleted at a wrong version'; end if;
  if not public.bot_session_delete(wa, 'telegram:111', 3) then raise exception 'FAIL: delete'; end if;
  if public.bot_session_delete(wa, 'telegram:111') then raise exception 'FAIL: deleted twice'; end if;

  -- Updates: the first caller holds it for 2 minutes; a resend in the hold is dropped; per business and bot.
  if not public.bot_seen_update(wa, '1001', 42) then raise exception 'FAIL: first update'; end if;
  if (select held_until from public.bot_updates where bot = '1001' and update_id = 42)
     not between now() + interval '119 seconds' and now() + interval '121 seconds' then
    raise exception 'FAIL: not held for 2 minutes';
  end if;
  if public.bot_seen_update(wa, '1001', 42) then raise exception 'FAIL: resend in the hold not dropped'; end if;
  if not public.bot_seen_update(wa, '1002', 42) then raise exception 'FAIL: another bot''s update'; end if;
  if not public.bot_seen_update(wa, '1001', 43, 5) then raise exception 'FAIL: short hold'; end if;
  if (select held_until from public.bot_updates where bot = '1001' and update_id = 43) < now() + interval '10 seconds' then
    raise exception 'FAIL: a hold under 10 s accepted';
  end if;
  -- Handled: done, never handled again, even after the hold.
  if not public.bot_update_done(wa, '1001', 42) then raise exception 'FAIL: done'; end if;
  if public.bot_update_done(wa, '1001', 42) then raise exception 'FAIL: done twice'; end if;
  if public.bot_update_done(wa, '1001', 99) then raise exception 'FAIL: done for an unknown update'; end if;
  update public.bot_updates set held_until = now() - interval '1 second' where bot = '1001' and update_id = 42;
  if public.bot_seen_update(wa, '1001', 42) then raise exception 'FAIL: a done update handled again'; end if;
  -- The request died while handling (crash): no done; once the hold runs out, the resend is handled again, by
  -- one caller only.
  update public.bot_updates set held_until = now() - interval '1 second' where bot = '1002' and update_id = 42;
  if not public.bot_seen_update(wa, '1002', 42) then raise exception 'FAIL: resend after a crash dropped'; end if;
  if public.bot_seen_update(wa, '1002', 42) then raise exception 'FAIL: crash resend taken twice'; end if;
  if not public.bot_update_done(wa, '1002', 42) then raise exception 'FAIL: done after the crash resend'; end if;
  -- Another business's update with the same bot and id is its own.
  if not public.bot_seen_update(wb, '1001', 42) then raise exception 'FAIL: other business'; end if;

  -- Sweep: expired notes and old updates go, live ones stay.
  perform public.bot_session_put(wa, 'telegram:113', 'telegram', '113', '{}', now() + interval '30 minutes');
  perform public.bot_session_put(wa, 'telegram:114', 'telegram', '114', '{}', now() + interval '30 minutes');
  update public.bot_sessions set expires_at = now() - interval '1 minute' where key = 'telegram:114';
  update public.bot_updates set created_at = now() - interval '3 days' where workspace_id = wa and bot = '1001' and update_id = 42;
  n := public.bot_sessions_sweep();
  if n <> 2 then raise exception 'FAIL: sweep removed %', n; end if;
  if not exists (select 1 from public.bot_sessions where key = 'telegram:113') then raise exception 'FAIL: sweep took live notes'; end if;
  if not exists (select 1 from public.bot_updates where bot = '1002' and update_id = 42) then raise exception 'FAIL: sweep took a new update'; end if;
  if exists (select 1 from public.bot_updates where workspace_id = wa and bot = '1001' and update_id = 42) then raise exception 'FAIL: sweep kept an old update'; end if;

  -- Members can't reach the claims or updates tables.
  if has_table_privilege('authenticated', 'public.reminder_claims', 'select') then raise exception 'FAIL: reminder_claims readable'; end if;
  if has_table_privilege('authenticated', 'public.bot_updates', 'select') then raise exception 'FAIL: bot_updates readable'; end if;

  -- The four cron jobs.
  select count(*) into n from cron.job
   where jobname in ('kopi-bot-tick', 'kopi-bot-health', 'kopi-bot-sweep', 'kopi-bot-cron-cleanup');
  if n <> 4 then raise exception 'FAIL: cron jobs %', n; end if;
  if (select schedule from cron.job where jobname = 'kopi-bot-tick') <> '* * * * *' then raise exception 'FAIL: tick schedule'; end if;
  if (select schedule from cron.job where jobname = 'kopi-bot-cron-cleanup') <> '30 19 * * *' then
    raise exception 'FAIL: cleanup schedule';
  end if;
  -- The daily cleanup: our jobs' runs older than 7 days go; a newer run, and another job's old run, stay.
  insert into cron.job_run_details(jobid, runid, database, username, command, status, start_time, end_time) values
    ((select jobid from cron.job where jobname = 'kopi-bot-tick'), 900000001, 'postgres', 'postgres', 'x', 'succeeded',
     now() - interval '8 days', now() - interval '8 days'),
    ((select jobid from cron.job where jobname = 'kopi-bot-health'), 900000002, 'postgres', 'postgres', 'x', 'failed',
     now() - interval '8 days', null),
    ((select jobid from cron.job where jobname = 'kopi-bot-tick'), 900000003, 'postgres', 'postgres', 'x', 'succeeded',
     now() - interval '6 days', now() - interval '6 days'),
    (987654321, 900000004, 'postgres', 'postgres', 'x', 'succeeded', now() - interval '30 days', now() - interval '30 days');
  execute (select command from cron.job where jobname = 'kopi-bot-cron-cleanup');
  if (select array_agg(runid order by runid) from cron.job_run_details where runid between 900000001 and 900000004)
     <> '{900000003,900000004}' then
    raise exception 'FAIL: cleanup kept %', (select array_agg(runid order by runid) from cron.job_run_details
                                             where runid between 900000001 and 900000004);
  end if;
end $$;

-- Browser roles: no execute on any new function.
do $$
declare f text; r text;
begin
  foreach f in array array['public.bot_claim_notifications(integer,integer)', 'public.bot_claim_reminder(uuid,integer,uuid,text)',
      'public.bot_release_reminder(uuid,integer,uuid,text)', 'public.bot_due_reminder_targets(timestamp with time zone)',
      'public.bot_session_get(uuid,text)', 'public.bot_session_put(uuid,text,text,text,jsonb,timestamp with time zone,integer)',
      'public.bot_session_delete(uuid,text,integer)', 'public.bot_seen_update(uuid,text,bigint,integer)',
      'public.bot_update_done(uuid,text,bigint)',
      'public.bot_sessions_sweep()', 'public._bot_ping(text)'] loop
    foreach r in array array['anon', 'authenticated'] loop
      if has_function_privilege(r, f, 'execute') then raise exception 'FAIL: % can call %', r, f; end if;
    end loop;
    if not has_function_privilege('service_role', f, 'execute') and f <> 'public._bot_ping(text)' then
      raise exception 'FAIL: service_role cannot call %', f;
    end if;
  end loop;
end $$;

select 'PASS' as result;
rollback;
