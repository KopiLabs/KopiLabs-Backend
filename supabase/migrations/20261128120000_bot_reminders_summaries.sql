-- Reminders and the daily schedule (service role only). The bot runs a timer (about once a minute), asks what
-- is due, sends it, then marks it sent. Nothing here sends anything itself; p_now is a parameter so it can be tested.
-- Reminder hours come from workspaces.settings.reminders_hours (default [24, 2]).
-- Rules: a booking is only reminded at an hour if it already existed at that time (no instant "24h" reminder for a
-- lesson booked 3 hours ahead); if several hours are overdue only the smallest is sent, and marking it also marks the
-- larger ones so the parent never gets two reminders back to back.
-- shortcut: the daily schedule time is read per workspace but the bot must poll at least every few minutes.

create table public.summary_log (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  day          date not null,
  sent_at      timestamptz not null default now(),
  primary key (workspace_id, day)
);
alter table public.summary_log enable row level security;   -- no policies: service role only
revoke all on public.summary_log from anon, authenticated;
grant all on public.summary_log to service_role;

create function public.bot_due_reminders(p_now timestamptz default now())
returns table(booking_id uuid, workspace_id uuid, hours int, audience text, channel_id uuid, channel_type text, chat_id text,
              service_name text, provider_name text, student_name text, start_at timestamptz, mode text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query
  with due as (
    select b.id as bid, min(h.hrs) as hrs
    from bookings b
    join workspaces w on w.id = b.workspace_id
    cross join lateral (select x::int as hrs
                        from jsonb_array_elements_text(coalesce(w.settings->'reminders_hours', '[24,2]'::jsonb)) x) h
    where b.status = 'confirmed' and b.start_at > p_now and b.start_at <= p_now + interval '7 days'
      and b.start_at - p_now <= make_interval(hours => h.hrs)
      and b.created_at <= b.start_at - make_interval(hours => h.hrs)
      and not (h.hrs = any(b.reminded))
    group by b.id
  )
  select b.id, b.workspace_id, d.hrs, 'parent'::text, t.channel_id, t.channel_type, t.chat_id,
         s.name, p.name, b.student_name, b.start_at, b.mode
  from due d
  join bookings b on b.id = d.bid
  left join services s on s.id = b.service_id
  left join providers p on p.id = b.provider_id
  cross join lateral public._contact_targets(b.workspace_id, b.parent_contact_id) t
  where b.parent_contact_id is not null
  union all
  select b.id, b.workspace_id, d.hrs, 'provider'::text, ch.id, ch.type, cl.chat_id,
         s.name, p.name, b.student_name, b.start_at, b.mode
  from due d
  join bookings b on b.id = d.bid
  left join services s on s.id = b.service_id
  left join providers p on p.id = b.provider_id
  join chat_links cl on cl.workspace_id = b.workspace_id and cl.role = 'tutor' and cl.provider_id = b.provider_id
  join channels ch on ch.id = cl.channel_id and ch.status = 'active';
end $$;

-- Call after sending all of a booking's reminders for p_hours (marks the larger overdue hours too).
create function public.bot_mark_reminded(p_booking uuid, p_hours int) returns void
language sql security definer set search_path = public as $$
  update bookings b set reminded = (
    select coalesce(array_agg(distinct u.x order by u.x), '{}')
    from unnest(b.reminded || array(select e::int from jsonb_array_elements_text(coalesce(w.settings->'reminders_hours', '[24,2]'::jsonb)) e
                                    where e::int >= p_hours) || p_hours) as u(x))
  from workspaces w where b.id = p_booking and w.id = b.workspace_id
$$;

-- One row per admin chat (always, even on an empty day) and per tutor chat that has lessons that day.
create function public.bot_due_daily_summaries(p_now timestamptz default now())
returns table(workspace_id uuid, day date, audience text, provider_id uuid, channel_id uuid, channel_type text, chat_id text,
              lessons jsonb, new_leads int)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  return query
  with w as (
    select ws.id as wid, (p_now at time zone ws.timezone)::date as d, ws.timezone as tz
    from workspaces ws
    where (p_now at time zone ws.timezone)::time >= coalesce((ws.settings->>'daily_summary_time')::time, '08:00'::time)
      and not exists (select 1 from summary_log sl
                      where sl.workspace_id = ws.id and sl.day = (p_now at time zone ws.timezone)::date)
  ), l as (
    select w.wid, b.provider_id, b.start_at,
           jsonb_build_object('start_at', b.start_at, 'end_at', b.end_at, 'service', s.name, 'provider', p.name,
                              'student', b.student_name, 'parent', c.name, 'mode', b.mode) as j
    from w
    join bookings b on b.workspace_id = w.wid and b.status = 'confirmed'
                   and b.start_at >= (w.d::timestamp at time zone w.tz)
                   and b.start_at <  ((w.d + 1)::timestamp at time zone w.tz)
    left join services s on s.id = b.service_id
    left join providers p on p.id = b.provider_id
    left join contacts c on c.id = b.parent_contact_id
  )
  select w.wid, w.d, 'admin'::text, null::uuid, t.channel_id, t.channel_type, t.chat_id,
         coalesce((select jsonb_agg(l.j order by l.start_at) from l where l.wid = w.wid), '[]'::jsonb),
         (select count(*)::int from leads x where x.workspace_id = w.wid and x.stage = 'new')
  from w cross join lateral public._notification_targets(w.wid, 'admin', null, null) t
  union all
  select w.wid, w.d, 'provider'::text, cl.provider_id, ch.id, ch.type, cl.chat_id,
         (select jsonb_agg(l.j order by l.start_at) from l where l.wid = w.wid and l.provider_id = cl.provider_id),
         0
  from w
  join chat_links cl on cl.workspace_id = w.wid and cl.role = 'tutor' and cl.provider_id is not null
  join channels ch on ch.id = cl.channel_id and ch.status = 'active'
  where exists (select 1 from l where l.wid = w.wid and l.provider_id = cl.provider_id);
end $$;

create function public.bot_mark_summary_sent(p_workspace uuid, p_day date) returns void
language sql security definer set search_path = public as $$
  insert into summary_log(workspace_id, day) values (p_workspace, p_day) on conflict do nothing
$$;

revoke execute on function public.bot_due_reminders(timestamptz), public.bot_mark_reminded(uuid, int),
  public.bot_due_daily_summaries(timestamptz), public.bot_mark_summary_sent(uuid, date) from public, anon, authenticated;
grant execute on function public.bot_due_reminders(timestamptz), public.bot_mark_reminded(uuid, int),
  public.bot_due_daily_summaries(timestamptz), public.bot_mark_summary_sent(uuid, date) to service_role;
