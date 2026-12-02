-- Independent tutors (free sign-up). A solo workspace (create_workspace(name, 'solo')) already IS an independent tutor: one owner,
-- one provider, own services, own booking link. This adds what a parent or student needs to choose them: a profile, plus rules for
-- when a tutor may be LISTED (shown in search / the tutor directory / later matching).
-- Students are not only children (A-level, uni, adult learners), so levels run from primary to adult learners.
-- Listing rule: profile complete (headline, >= 1 subject, >= 1 level, a rate, online or in person) AND, if the tutor teaches
-- minors, the ID check is 'verified'. Rif verifies by hand for now (admin_set_id_check); the tutor can only request a check.
-- shortcut: no document upload and no integration with an ID service; "verified" is a manual decision by the platform owner.
-- shortcut: the booking link of an unlisted tutor still works for anyone who has it (same as unlisted businesses); the check
--           gates Kopi Labs recommending them, not a tutor's own students. Public pages show an "ID verified" badge.
-- shortcut: rate_cents is an indicative hourly rate for the profile; actual prices stay on the services.
-- shortcut: only solo workspaces have profiles; business tutors get theirs when matching includes company tutors.

create table public.tutor_profiles (
  provider_id      uuid primary key references public.providers(id) on delete cascade,
  workspace_id     uuid not null unique references public.workspaces(id) on delete cascade,
  headline         text not null default '' check (length(headline) <= 100),
  bio              text not null default '' check (length(bio) <= 1500),
  subjects         text[] not null default '{}' check (cardinality(subjects) <= 20),
  levels           text[] not null default '{}' check (levels <@ array['Primary','PSLE','Secondary','O-level','N-level','IP',
                     'JC / A-level','IB','Polytechnic','University','Adult learner']),
  areas            text[] not null default '{}' check (cardinality(areas) <= 10),
  online           boolean not null default false,
  in_person        boolean not null default true,
  rate_cents       int  not null default 0 check (rate_cents between 0 and 100000),
  experience_years int  not null default 0 check (experience_years between 0 and 60),
  teaches_minors   boolean not null default true,       -- safe default: assume children until the tutor says otherwise
  id_check_status  text not null default 'none' check (id_check_status in ('none','pending','verified','rejected')),
  id_checked_at    timestamptz,
  updated_at       timestamptz not null default now()
);
alter table public.tutor_profiles enable row level security;
create policy tutor_profiles_read on public.tutor_profiles for select using (public.is_member(workspace_id));
revoke all on public.tutor_profiles from anon, authenticated;
grant select on public.tutor_profiles to authenticated;      -- writes only through the functions below
grant all on public.tutor_profiles to service_role;

-- Can this solo workspace be listed right now?
create function public.tutor_can_list(p_workspace uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from tutor_profiles t
     where t.workspace_id = p_workspace and t.headline <> '' and cardinality(t.subjects) >= 1 and cardinality(t.levels) >= 1
       and t.rate_cents > 0 and (t.online or t.in_person)
       and (not t.teaches_minors or t.id_check_status = 'verified'))
$$;

-- A solo tutor cannot be listed until eligible (the owner can still edit the column directly, so the rule lives in a trigger).
create function public.workspaces_check_tutor_listing() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.type = 'solo' and new.listed and not public.tutor_can_list(new.id) then
    raise exception 'Finish your profile (and the ID check if you teach minors) before listing';
  end if;
  return new;
end $$;
create trigger workspaces_tutor_listing before insert or update of listed on public.workspaces
  for each row execute function public.workspaces_check_tutor_listing();

-- Unlist when a change makes the tutor ineligible. Runs inside the functions below.
create function public._tutor_relist_check(p_workspace uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.tutor_can_list(p_workspace) then update workspaces set listed = false where id = p_workspace and listed; end if;
end $$;

-- The tutor (owner of their own solo workspace) saves their profile. Everything except the ID check is theirs to set.
create function public.save_tutor_profile(p_workspace uuid, p_headline text, p_bio text, p_subjects text[], p_levels text[],
                                          p_areas text[], p_online boolean, p_in_person boolean, p_rate_cents int,
                                          p_experience_years int, p_teaches_minors boolean)
returns void language plpgsql security definer set search_path = public as $$
declare prov uuid; subj text[]; ar text[];
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  if not exists (select 1 from workspaces w where w.id = p_workspace and w.type = 'solo') or not public.is_owner(p_workspace)
    then raise exception 'Not allowed'; end if;
  select id into prov from providers where workspace_id = p_workspace and user_id = auth.uid();
  if prov is null then raise exception 'Not allowed'; end if;

  select coalesce(array_agg(distinct s), '{}') into subj from (select left(trim(x), 40) s from unnest(coalesce(p_subjects, '{}')) x) q where s <> '';
  select coalesce(array_agg(distinct s), '{}') into ar   from (select left(trim(x), 40) s from unnest(coalesce(p_areas, '{}'))    x) q where s <> '';
  if cardinality(subj) > 20 or cardinality(ar) > 10 then raise exception 'Too many subjects or areas'; end if;

  insert into tutor_profiles(provider_id, workspace_id, headline, bio, subjects, levels, areas, online, in_person, rate_cents,
                             experience_years, teaches_minors)
  values (prov, p_workspace, left(trim(coalesce(p_headline, '')), 100), left(trim(coalesce(p_bio, '')), 1500), subj,
          coalesce(p_levels, '{}'), ar, coalesce(p_online, false), coalesce(p_in_person, true), coalesce(p_rate_cents, 0),
          coalesce(p_experience_years, 0), coalesce(p_teaches_minors, true))
  on conflict (provider_id) do update set
    headline = excluded.headline, bio = excluded.bio, subjects = excluded.subjects, levels = excluded.levels, areas = excluded.areas,
    online = excluded.online, in_person = excluded.in_person, rate_cents = excluded.rate_cents,
    experience_years = excluded.experience_years, teaches_minors = excluded.teaches_minors, updated_at = now();
  perform public._tutor_relist_check(p_workspace);
end $$;

-- The tutor asks for the ID check (needed only if they teach minors). Rif reviews by hand.
create function public.request_id_check(p_workspace uuid) returns text
language plpgsql security definer set search_path = public as $$
declare st text;
begin
  if auth.uid() is null or not public.is_owner(p_workspace) then raise exception 'Not allowed'; end if;
  select id_check_status into st from tutor_profiles where workspace_id = p_workspace;
  if st is null then raise exception 'Save your profile first'; end if;
  if st in ('none', 'rejected') then
    update tutor_profiles set id_check_status = 'pending', updated_at = now() where workspace_id = p_workspace;
    return 'pending';
  end if;
  return st;
end $$;

-- Platform owner only (service role): record the result of the check. Anything but 'verified' unlists a tutor who teaches minors.
create function public.admin_set_id_check(p_provider uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare w uuid;
begin
  if p_status not in ('none','pending','verified','rejected') then raise exception 'Unknown status'; end if;
  update tutor_profiles set id_check_status = p_status, id_checked_at = case when p_status = 'verified' then now() else null end,
                            updated_at = now()
   where provider_id = p_provider returning workspace_id into w;
  if w is null then raise exception 'Unknown tutor'; end if;
  perform public._tutor_relist_check(w);
end $$;

-- Public reads for the website's SERVER (service role). Nothing private: no phone, email, user id or ID-check detail.
create function public.web_get_tutor(p_slug text)
returns table(workspace_id uuid, slug text, name text, headline text, bio text, subjects text[], levels text[], areas text[],
              online boolean, in_person boolean, rate_cents int, experience_years int, id_verified boolean, listed boolean)
language sql stable security definer set search_path = public as $$
  select w.id, w.slug, w.name, t.headline, t.bio, t.subjects, t.levels, t.areas, t.online, t.in_person, t.rate_cents,
         t.experience_years, t.id_check_status = 'verified', w.listed
    from workspaces w join tutor_profiles t on t.workspace_id = w.id
   where w.slug = lower(trim(p_slug)) and w.type = 'solo'
$$;

-- Directory of LISTED tutors, newest profile update first. Subject matches part of a subject name (case-insensitive); level is exact.
create function public.web_list_tutors(p_subject text default null, p_level text default null, p_limit int default 20)
returns table(slug text, name text, headline text, subjects text[], levels text[], areas text[], online boolean, in_person boolean,
              rate_cents int, experience_years int, id_verified boolean)
language sql stable security definer set search_path = public as $$
  select w.slug, w.name, t.headline, t.subjects, t.levels, t.areas, t.online, t.in_person, t.rate_cents, t.experience_years,
         t.id_check_status = 'verified'
    from workspaces w join tutor_profiles t on t.workspace_id = w.id
   where w.type = 'solo' and w.listed
     and (nullif(trim(p_subject), '') is null or exists (select 1 from unnest(t.subjects) s where position(lower(trim(p_subject)) in lower(s)) > 0))
     and (nullif(trim(p_level), '') is null or trim(p_level) = any (t.levels))
   order by t.updated_at desc, w.slug
   limit least(greatest(coalesce(p_limit, 20), 1), 50)
$$;

revoke execute on function public.workspaces_check_tutor_listing() from public, anon, authenticated;   -- trigger only; firing needs no EXECUTE
revoke execute on function public.tutor_can_list(uuid), public._tutor_relist_check(uuid), public.admin_set_id_check(uuid, text),
  public.web_get_tutor(text), public.web_list_tutors(text, text, int) from public, anon, authenticated;
grant execute on function public.tutor_can_list(uuid), public._tutor_relist_check(uuid), public.admin_set_id_check(uuid, text),
  public.web_get_tutor(text), public.web_list_tutors(text, text, int) to service_role;
revoke execute on function public.save_tutor_profile(uuid, text, text, text[], text[], text[], boolean, boolean, int, int, boolean),
  public.request_id_check(uuid) from public, anon;
grant execute on function public.save_tutor_profile(uuid, text, text, text[], text[], text[], boolean, boolean, int, int, boolean),
  public.request_id_check(uuid) to authenticated, service_role;
