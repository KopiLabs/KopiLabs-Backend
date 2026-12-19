-- Customer record: what the customer page shows beyond the basics.
--   contacts.source          where the customer came from (null = not recorded)
--   contacts.assigned_to     the account owner: a member of the same business
--   contacts.marketing_ok    promotional messages allowed (separate from the bot's service-message consent_at)
--   follow_ups               things to do for a customer, with a due date
--   contact_files            documents on a customer; the files live in the private storage bucket 'contact-files'
--   team_names()             the business's team for display (any member may read it)
-- Add-only for the bot: new nullable or defaulted columns and new tables; no bot_* function or existing policy changes.
-- Known gap: deleting a customer deletes the file rows but not the stored files; do that in the PDPA deletion routine.

alter table public.contacts
  add column source text check (source in ('bot','web','walk_in','phone','referral','other')),
  add column assigned_to uuid references auth.users(id) on delete set null,
  add column marketing_ok boolean not null default false,
  add column marketing_ok_at timestamptz;

-- The guard from front_desk_role, extended: only owner, admin or front desk may change the account owner or the marketing
-- consent; the account owner must belong to the same business; the marketing time follows the switch.
create or replace function public.contacts_guard_links() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null then
    if not public.is_staff(old.workspace_id)
       and (new.workspace_id is distinct from old.workspace_id or new.kind is distinct from old.kind
            or new.chat_id is distinct from old.chat_id or new.channel is distinct from old.channel
            or new.parent_id is distinct from old.parent_id) then
      raise exception 'Only the owner or admin can change a customer''s chat link' using hint = 'not_allowed';
    end if;
    if not public.can_serve(old.workspace_id)
       and (new.assigned_to is distinct from old.assigned_to or new.marketing_ok is distinct from old.marketing_ok) then
      raise exception 'Only the owner, admin or front desk can change the account owner or marketing consent' using hint = 'not_allowed';
    end if;
  end if;
  if new.assigned_to is not null and new.assigned_to is distinct from old.assigned_to
     and not exists (select 1 from public.members m where m.workspace_id = new.workspace_id and m.user_id = new.assigned_to) then
    raise exception 'The account owner must be on the team' using hint = 'not_on_team';
  end if;
  if new.marketing_ok is distinct from old.marketing_ok then
    new.marketing_ok_at := case when new.marketing_ok then now() else null end;
  end if;
  return new;
end $$;

-- Team for display and for choosing an account owner. Any member of the business may read it.
create function public.team_names(p_workspace uuid)
returns table(user_id uuid, email text, role text)
language sql stable security definer set search_path = public as $$
  select m.user_id, u.email::text, m.role
  from public.members m join auth.users u on u.id = m.user_id
  where m.workspace_id = p_workspace and public.is_member(p_workspace)
  order by m.created_at
$$;
revoke execute on function public.team_names(uuid) from public, anon;
grant execute on function public.team_names(uuid) to authenticated, service_role;

-- Follow-ups --------------------------------------------------------------------------------------------------
create table public.follow_ups (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  contact_id   uuid not null references public.contacts(id) on delete cascade,
  title        text not null check (length(title) between 1 and 200),
  due_at       timestamptz not null,
  assigned_to  uuid references auth.users(id) on delete set null,
  done_at      timestamptz,
  done_by      uuid references auth.users(id) on delete set null,
  created_by   uuid default auth.uid() references auth.users(id) on delete set null,
  created_at   timestamptz not null default now()
);
create index follow_ups_contact_idx on public.follow_ups(contact_id, due_at);
create index follow_ups_open_idx on public.follow_ups(workspace_id, due_at) where done_at is null;
alter table public.follow_ups enable row level security;
-- Owner, admin, front desk: every follow-up in the business (no delete grant: finish them instead).
create policy follow_ups_serve on public.follow_ups for all
  using (public.can_serve(workspace_id))
  with check (public.can_serve(workspace_id)
              and exists (select 1 from public.contacts c where c.id = follow_ups.contact_id and c.workspace_id = follow_ups.workspace_id));
-- Staff: follow-ups on the customers they can already see (the subquery runs under the contacts policy).
create policy follow_ups_provider_read on public.follow_ups for select
  using (exists (select 1 from public.contacts c where c.id = follow_ups.contact_id and c.workspace_id = follow_ups.workspace_id));
create policy follow_ups_provider_insert on public.follow_ups for insert
  with check (public.is_member(workspace_id)
              and exists (select 1 from public.contacts c where c.id = follow_ups.contact_id and c.workspace_id = follow_ups.workspace_id));
create policy follow_ups_provider_update on public.follow_ups for update
  using (exists (select 1 from public.contacts c where c.id = follow_ups.contact_id and c.workspace_id = follow_ups.workspace_id))
  with check (public.is_member(workspace_id)
              and exists (select 1 from public.contacts c where c.id = follow_ups.contact_id and c.workspace_id = follow_ups.workspace_id));
grant select, insert, update on public.follow_ups to authenticated;
grant all on public.follow_ups to service_role;

-- Documents ---------------------------------------------------------------------------------------------------
create table public.contact_files (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  contact_id   uuid not null references public.contacts(id) on delete cascade,
  path         text not null unique,
  name         text not null check (length(name) between 1 and 200),
  size_bytes   integer not null check (size_bytes between 1 and 10485760),
  content_type text not null,
  uploaded_by  uuid default auth.uid() references auth.users(id) on delete set null,
  created_at   timestamptz not null default now()
);
create index contact_files_contact_idx on public.contact_files(contact_id, created_at desc);
alter table public.contact_files enable row level security;
create policy contact_files_serve on public.contact_files for all
  using (public.can_serve(workspace_id))
  with check (public.can_serve(workspace_id)
              and exists (select 1 from public.contacts c where c.id = contact_files.contact_id and c.workspace_id = contact_files.workspace_id));
grant select, insert, delete on public.contact_files to authenticated;
grant all on public.contact_files to service_role;

-- Storage: a private bucket; the first folder in a file's path is the business id, so access follows the business.
create function public.can_serve_path(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select case when split_part(p, '/', 1) ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
              then public.can_serve(split_part(p, '/', 1)::uuid) else false end
$$;
revoke execute on function public.can_serve_path(text) from public, anon;
grant execute on function public.can_serve_path(text) to authenticated, service_role;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('contact-files', 'contact-files', false, 10485760, array['application/pdf', 'image/png', 'image/jpeg'])
on conflict (id) do nothing;

create policy contact_files_read on storage.objects for select to authenticated
  using (bucket_id = 'contact-files' and public.can_serve_path(name));
create policy contact_files_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'contact-files' and public.can_serve_path(name));
create policy contact_files_remove on storage.objects for delete to authenticated
  using (bucket_id = 'contact-files' and public.can_serve_path(name));
