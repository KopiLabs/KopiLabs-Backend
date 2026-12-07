-- Before real data: an audit log, a shared rate limit for the public website, and more reserved page names.

-- 1. Audit log: who changed which record, and which fields. Never the values, so it holds no names or phone numbers.
create table public.audit_log (
  id           bigint generated always as identity primary key,
  workspace_id uuid not null,                      -- no foreign key: the trail outlives what it describes
  table_name   text not null,
  row_id       uuid,
  action       text not null check (action in ('insert','update','delete')),
  actor        uuid,                               -- the signed-in user; null = our server (bot, website, operations)
  changed      text[] not null default '{}',       -- column names, for updates
  at           timestamptz not null default now()
);
create index audit_log_workspace_idx on public.audit_log(workspace_id, at desc);
alter table public.audit_log enable row level security;
revoke all on public.audit_log from public, anon, authenticated, service_role;
grant select on public.audit_log to authenticated, service_role;
create policy audit_log_staff_read on public.audit_log for select using (public.is_staff(workspace_id));

create function public._audit() returns trigger language plpgsql security definer set search_path = public as $$
declare n jsonb; o jsonb; r jsonb; cols text[] := '{}'; ws uuid;
begin
  if tg_op <> 'DELETE' then n := to_jsonb(new); end if;
  if tg_op <> 'INSERT' then o := to_jsonb(old); end if;
  r := coalesce(n, o);
  if tg_op = 'UPDATE' then
    select coalesce(array_agg(k order by k), '{}') into cols from jsonb_object_keys(n) k where n->k is distinct from o->k;
    if cardinality(cols) = 0 then return null; end if;
  end if;
  ws := case when tg_table_name = 'workspaces' then (r->>'id')::uuid else (r->>'workspace_id')::uuid end;
  if tg_table_name = 'provider_services' then            -- the link table has no business column of its own
    select p.workspace_id into ws from providers p where p.id = (r->>'provider_id')::uuid;
  end if;
  if ws is null then return null; end if;                -- only when its tutor is being deleted, which is logged itself
  insert into audit_log(workspace_id, table_name, row_id, action, actor, changed)
  values (ws, tg_table_name, coalesce(r->>'id', r->>'provider_id')::uuid, lower(tg_op), auth.uid(), cols);
  return null;
end $$;
revoke execute on function public._audit() from public, anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['workspaces','members','providers','services','provider_services','availability_rules',
                           'availability_exceptions','contacts','leads','bookings','faq','custom_fields','channels','tutor_profiles'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public._audit()', t || '_audit', t);
  end loop;
end $$;

-- 2. Rate limit shared by every website server instance. The website sends a scrambled key, never a raw IP address.
create table public.rate_hits (
  key text not null,
  at  timestamptz not null default now()
);
create index rate_hits_key_idx on public.rate_hits(key, at);
create index rate_hits_at_idx on public.rate_hits(at);
alter table public.rate_hits enable row level security;
revoke all on public.rate_hits from public, anon, authenticated;
grant all on public.rate_hits to service_role;

create function public.web_allow(p_key text, p_max int, p_window_seconds int) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform pg_advisory_xact_lock(hashtextextended(p_key, 2));
  delete from rate_hits where at < now() - interval '1 day';
  if (select count(*) from rate_hits where key = p_key and at > now() - make_interval(secs => p_window_seconds)) >= p_max
    then return false; end if;
  insert into rate_hits(key) values (left(p_key, 200));
  return true;
end $$;
revoke execute on function public.web_allow(text, int, int) from public, anon, authenticated;
grant execute on function public.web_allow(text, int, int) to service_role;

-- 3. Page names a business may not take, because the website needs them.
alter table public.workspaces drop constraint workspaces_slug_reserved;
alter table public.workspaces add constraint workspaces_slug_reserved check (slug not in
  ('admin','tutor','tutors','start','help','api','www','kopilabs','book','app','login','logout','signup','register',
   'support','privacy','terms','pricing','about','contact','settings','dashboard','account'));

create or replace function public.workspaces_set_slug() returns trigger language plpgsql set search_path = public as $$
declare base text; cand text;
begin
  if new.slug is not null then return new; end if;
  base := trim(both '-' from left(regexp_replace(lower(new.name), '[^a-z0-9]+', '-', 'g'), 30));
  if length(base) < 3 or base in
    ('admin','tutor','tutors','start','help','api','www','kopilabs','book','app','login','logout','signup','register',
     'support','privacy','terms','pricing','about','contact','settings','dashboard','account')
    then base := 'workspace'; end if;
  cand := base;
  while exists (select 1 from public.workspaces where slug = cand) loop
    cand := base || '-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 4);
  end loop;
  new.slug := cand;
  return new;
end $$;
