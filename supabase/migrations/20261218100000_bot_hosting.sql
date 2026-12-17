-- Bot hosting on Vercel (webhooks): what the bot needs from the database once it runs as short serverless
-- requests instead of one long-running process. Add-only: nothing existing is renamed, removed or reshaped;
-- the old polling calls (bot_pending_notifications, bot_mark_reminded) stay as they are.
--
-- 1. Claims, so two requests running at once never send the same alert or reminder twice:
--    bot_claim_notifications (a lease on each alert); reminders per recipient (reminder_claims,
--    bot_due_reminder_targets, bot_claim_reminder, bot_release_reminder when a send never reached Telegram).
-- 2. The bot's notes per chat in bot_sessions (booking drafts, the "didn't understand" count), with a version
--    for compare-and-set and an expiry. Updates from Telegram held while one request handles them (bot_updates):
--    a resend in the hold is dropped, a resend after it (the request died) is handled.
-- 3. Wake-ups: a new alert, and every minute (Supabase Cron), POST to the bot. The address and the shared
--    secret are read from Vault by name (kopi_bot_base_url, kopi_bot_secret), set by hand, never in git;
--    while they are missing nothing is sent, so local and CI databases stay quiet. The cron run history of
--    these jobs (cron.job_run_details) is kept 7 days.
-- Service role only, like every bot_* function.

create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;

-- 1. Claims ---------------------------------------------------------------------------------------------------
alter table public.notifications add column if not exists claimed_at timestamptz;

-- Like bot_pending_notifications, but each alert returned is leased to this caller for p_lease_seconds: a second
-- caller in that time skips it. Mark it delivered after sending (bot_mark_delivered); if the caller dies, the
-- lease runs out and the next call takes it again.
create function public.bot_claim_notifications(p_limit int default 50, p_lease_seconds int default 120)
returns table(notification_id uuid, workspace_id uuid, audience text, kind text, payload jsonb,
              channel_id uuid, channel_type text, chat_id text, created_at timestamptz)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare ids uuid[];
begin
  delete from notifications n where n.created_at < now() - interval '7 days';
  update notifications n set delivered_at = now()
   where n.delivered_at is null and n.audience in ('parent', 'provider')
     and not exists (select 1 from public._notification_targets(n.workspace_id, n.audience, n.provider_id, n.contact_id));
  with c as (
    select n.id from notifications n
     where n.delivered_at is null and n.created_at > now() - interval '24 hours'
       and (n.claimed_at is null or n.claimed_at < now() - make_interval(secs => greatest(p_lease_seconds, 10)))
     order by n.created_at
     limit least(greatest(p_limit, 1), 200)
     for update skip locked
  ), u as (
    update notifications n set claimed_at = now() from c where n.id = c.id returning n.id
  )
  select array_agg(u.id) into ids from u;
  return query
  select p.id, p.workspace_id, p.audience, p.kind, p.payload, t.channel_id, t.channel_type, t.chat_id, p.created_at
  from notifications p
  cross join lateral public._notification_targets(p.workspace_id, p.audience, p.provider_id, p.contact_id) t
  where p.id = any(coalesce(ids, '{}'))
  order by p.created_at;
end $$;

-- Reminders, one claim per recipient (booking, hour, chat; Winston 17 Dec): a parent whose send failed is retried
-- even if the tutor got theirs. The bot claims a recipient before sending and releases the claim only when the
-- send clearly never reached Telegram. bookings.reminded is still the end state: once every recipient of a
-- booking's due hour is claimed, bot_due_reminder_targets marks it (as bot_mark_reminded does).
create table public.reminder_claims (
  booking_id uuid not null references public.bookings(id) on delete cascade,
  hours      int  not null,
  channel_id uuid not null,
  chat_id    text not null,
  claimed_at timestamptz not null default now(),
  primary key (booking_id, hours, channel_id, chat_id)
);
alter table public.reminder_claims enable row level security;   -- no policies: service role only
revoke all on public.reminder_claims from anon, authenticated;
grant all on public.reminder_claims to service_role;

-- bot_due_reminders without the recipients already claimed. A booking whose every recipient for its due hour is
-- claimed is marked reminded first, so it leaves the list.
create function public.bot_due_reminder_targets(p_now timestamptz default now())
returns table(booking_id uuid, workspace_id uuid, hours int, audience text, channel_id uuid, channel_type text,
              chat_id text, service_name text, provider_name text, student_name text, start_at timestamptz, mode text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare r record;
begin
  for r in
    select d.booking_id as bid, d.hours as hrs from public.bot_due_reminders(p_now) d
    group by d.booking_id, d.hours
    having bool_and(exists (select 1 from reminder_claims c where c.booking_id = d.booking_id and c.hours = d.hours
                                and c.channel_id = d.channel_id and c.chat_id = d.chat_id))
  loop
    perform public.bot_mark_reminded(r.bid, r.hrs);
  end loop;
  return query
  select d.* from public.bot_due_reminders(p_now) d
  where not exists (select 1 from reminder_claims c where c.booking_id = d.booking_id and c.hours = d.hours
                    and c.channel_id = d.channel_id and c.chat_id = d.chat_id);
end $$;

-- True for the first caller only: this recipient's reminder for these hours is theirs to send. False for an
-- unknown booking.
create function public.bot_claim_reminder(p_booking uuid, p_hours int, p_channel uuid, p_chat_id text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare done boolean;
begin
  if not exists (select 1 from bookings where id = p_booking) then
    return false;
  end if;
  insert into reminder_claims (booking_id, hours, channel_id, chat_id) values (p_booking, p_hours, p_channel, p_chat_id)
  on conflict do nothing
  returning true into done;
  return coalesce(done, false);
end $$;

-- Undo one recipient's claim when the send clearly never reached Telegram, so the next tick tries that recipient
-- again. If the booking was already marked reminded (every recipient claimed), p_hours and the larger hours come
-- off it again; recipients who got theirs keep their claims, so they aren't sent it twice. True if a claim went.
create function public.bot_release_reminder(p_booking uuid, p_hours int, p_channel uuid, p_chat_id text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare done boolean;
begin
  delete from reminder_claims c
   where c.booking_id = p_booking and c.hours = p_hours and c.channel_id = p_channel and c.chat_id = p_chat_id
  returning true into done;
  if done then
    update bookings b set reminded = array(select x from unnest(b.reminded) x where x < p_hours order by x)
     where b.id = p_booking and p_hours = any(b.reminded);
  end if;
  return coalesce(done, false);
end $$;

-- 2. The bot's notes per chat ---------------------------------------------------------------------------------
alter table public.bot_sessions add column if not exists version int not null default 1;
alter table public.bot_sessions add column if not exists updated_at timestamptz not null default now();
alter table public.bot_sessions add column if not exists expires_at timestamptz;
create index if not exists bot_sessions_expires_idx on public.bot_sessions(expires_at) where expires_at is not null;

-- The chat's notes, unless they have expired.
create function public.bot_session_get(p_workspace uuid, p_key text)
returns table(state_data jsonb, version int, expires_at timestamptz)
language sql stable security definer set search_path = public as $$
  select s.state_data, s.version, s.expires_at from bot_sessions s
  where s.workspace_id = p_workspace and s.key = p_key and (s.expires_at is null or s.expires_at > now())
$$;

-- Save the chat's notes. p_version null = new notes (an expired row may be replaced); otherwise only if the row
-- is still at p_version. Returns the new version, or null if someone else saved first (nothing changed).
-- The notes expire at p_expires_at: in the future, at most one day ahead. At most 16 kB.
create function public.bot_session_put(p_workspace uuid, p_key text, p_channel text, p_chat_id text,
                                       p_state jsonb, p_expires_at timestamptz, p_version int default null)
returns int
language plpgsql security definer set search_path = public as $$
declare v int;
begin
  if p_expires_at is null or p_expires_at <= now() or p_expires_at > now() + interval '1 day' then
    raise exception 'Expiry must be within a day' using hint = 'bad_expiry';
  end if;
  if octet_length(coalesce(p_state, '{}'::jsonb)::text) > 16384 then
    raise exception 'Notes too large' using hint = 'too_large';
  end if;
  if p_version is null then
    insert into bot_sessions as s (workspace_id, key, channel, chat_id, state_data, expires_at)
    values (p_workspace, p_key, p_channel, p_chat_id, coalesce(p_state, '{}'::jsonb), p_expires_at)
    on conflict (workspace_id, key) do update
      set state_data = excluded.state_data, expires_at = excluded.expires_at, channel = excluded.channel,
          chat_id = excluded.chat_id, version = s.version + 1, updated_at = now()
      where s.expires_at is not null and s.expires_at <= now()
    returning s.version into v;
  else
    update bot_sessions s set state_data = coalesce(p_state, '{}'::jsonb), expires_at = p_expires_at,
           version = s.version + 1, updated_at = now()
     where s.workspace_id = p_workspace and s.key = p_key and s.version = p_version
    returning s.version into v;
  end if;
  return v;
end $$;

-- Delete the chat's notes (finished or cancelled). p_version: only if still at it. True if a row was deleted.
create function public.bot_session_delete(p_workspace uuid, p_key text, p_version int default null)
returns boolean
language sql security definer set search_path = public as $$
  with d as (delete from bot_sessions s
             where s.workspace_id = p_workspace and s.key = p_key and (p_version is null or s.version = p_version)
             returning 1)
  select exists (select 1 from d)
$$;

-- Updates from Telegram (Winston, 17 Dec): one request holds an update while it handles it, as the alert claims
-- do. Telegram sends an update again when we answer slowly or not at all: a resend during the hold is dropped; a
-- resend after the hold ran out (the request died before finishing) is handled again. Done = never again.
create table public.bot_updates (
  workspace_id uuid   not null references public.workspaces(id) on delete cascade,
  bot          text   not null,
  update_id    bigint not null,
  state        text   not null default 'handling' check (state in ('handling', 'done')),
  held_until   timestamptz not null,
  created_at   timestamptz not null default now(),
  primary key (workspace_id, bot, update_id)
);
alter table public.bot_updates enable row level security;   -- no policies: service role only
revoke all on public.bot_updates from anon, authenticated;
grant all on public.bot_updates to service_role;

-- True when this caller is to handle the update: it's new, or the hold on it ran out before it was done. The
-- caller then holds it for p_hold_seconds (10 to 600). False while another caller holds it, and once it's done.
create function public.bot_seen_update(p_workspace uuid, p_bot text, p_update_id bigint, p_hold_seconds int default 120)
returns boolean
language plpgsql security definer set search_path = public as $$
declare mine boolean;
begin
  insert into bot_updates as u (workspace_id, bot, update_id, held_until)
  values (p_workspace, p_bot, p_update_id, now() + make_interval(secs => least(greatest(p_hold_seconds, 10), 600)))
  on conflict (workspace_id, bot, update_id) do update
    set held_until = excluded.held_until
    where u.state = 'handling' and u.held_until <= now()
  returning true into mine;
  return coalesce(mine, false);
end $$;

-- The update was handled (an error the bot dealt with counts): never handled again. True if it was being handled.
create function public.bot_update_done(p_workspace uuid, p_bot text, p_update_id bigint)
returns boolean
language sql security definer set search_path = public as $$
  with d as (update bot_updates u set state = 'done'
             where u.workspace_id = p_workspace and u.bot = p_bot and u.update_id = p_update_id
               and u.state = 'handling'
             returning 1)
  select exists (select 1 from d)
$$;

-- Deletes expired notes, updates older than two days and old reminder claims. Returns how many notes and
-- updates went. Run by Supabase Cron.
create function public.bot_sessions_sweep() returns int
language plpgsql security definer set search_path = public as $$
declare a int; b int;
begin
  delete from bot_sessions where expires_at is not null and expires_at <= now();
  get diagnostics a = row_count;
  delete from bot_updates where created_at < now() - interval '2 days';   -- Telegram keeps an update 24 h
  get diagnostics b = row_count;
  delete from reminder_claims where claimed_at < now() - interval '8 days';   -- reminders look 7 days ahead
  return a + b;
end $$;

-- 3. Wake-ups --------------------------------------------------------------------------------------------------
-- POST {} to the bot's address + p_path with the shared secret in X-Kopi-Secret. Returns pg_net's request id,
-- or null when Vault has no address or secret yet (nothing sent). Never raises: an alert insert must not fail
-- because the bot can't be reached (the every-minute tick takes it later).
create function public._bot_ping(p_path text) returns bigint
language plpgsql security definer set search_path = public as $$
declare base text; secret text;
begin
  select s.decrypted_secret into base from vault.decrypted_secrets s where s.name = 'kopi_bot_base_url';
  select s.decrypted_secret into secret from vault.decrypted_secrets s where s.name = 'kopi_bot_secret';
  if coalesce(base, '') = '' or coalesce(secret, '') = '' then
    return null;
  end if;
  return net.http_post(url := rtrim(base, '/') || p_path,
                       body := '{}'::jsonb,
                       headers := jsonb_build_object('Content-Type', 'application/json', 'X-Kopi-Secret', secret),
                       timeout_milliseconds := 5000);
exception when others then
  raise warning 'bot ping % failed: %', p_path, sqlstate;
  return null;
end $$;

create function public._bot_alerts_ping() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public._bot_ping('/api/alerts');
  return null;
end $$;

-- Once per insert statement (a booking that writes several alerts wakes the bot once).
create trigger notifications_wake_bot after insert on public.notifications
  for each statement execute function public._bot_alerts_ping();

-- Every minute: reminders, alerts a wake-up missed or a lease let go. Every 5 minutes: the health check.
-- Every 10 minutes: expired notes out. Daily at 19:30 UTC (03:30 Singapore): the run history of these jobs older
-- than 7 days (pg_cron keeps every run, about 1,900 rows a day from these). Other jobs' history is left alone.
-- cron.schedule with a name replaces a job of that name.
select cron.schedule('kopi-bot-tick', '* * * * *', $cron$select public._bot_ping('/api/tick')$cron$);
select cron.schedule('kopi-bot-health', '*/5 * * * *', $cron$select public._bot_ping('/api/health')$cron$);
select cron.schedule('kopi-bot-sweep', '*/10 * * * *', $cron$select public.bot_sessions_sweep()$cron$);
select cron.schedule('kopi-bot-cron-cleanup', '30 19 * * *', $cron$delete from cron.job_run_details
  where jobid in (select jobid from cron.job where jobname like 'kopi-bot-%')
    and coalesce(end_time, start_time) < now() - interval '7 days'$cron$);

-- Grants: service role only.
revoke execute on function public.bot_claim_notifications(int, int), public.bot_claim_reminder(uuid, int, uuid, text),
  public.bot_release_reminder(uuid, int, uuid, text), public.bot_due_reminder_targets(timestamptz),
  public.bot_session_get(uuid, text), public.bot_session_put(uuid, text, text, text, jsonb, timestamptz, int),
  public.bot_session_delete(uuid, text, int), public.bot_seen_update(uuid, text, bigint, int),
  public.bot_update_done(uuid, text, bigint),
  public.bot_sessions_sweep(), public._bot_ping(text), public._bot_alerts_ping()
  from public, anon, authenticated;
grant execute on function public.bot_claim_notifications(int, int), public.bot_claim_reminder(uuid, int, uuid, text),
  public.bot_release_reminder(uuid, int, uuid, text), public.bot_due_reminder_targets(timestamptz),
  public.bot_session_get(uuid, text), public.bot_session_put(uuid, text, text, text, jsonb, timestamptz, int),
  public.bot_session_delete(uuid, text, int), public.bot_seen_update(uuid, text, bigint, int),
  public.bot_update_done(uuid, text, bigint),
  public.bot_sessions_sweep()
  to service_role;
