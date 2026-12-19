-- Customer fields: the owner or admin decides which extra boxes a customer page has; the team fills them in.
-- Builds on the unused custom_fields table. Values live in their own table, not contacts.custom (which the bot writes), so
-- a box hidden from staff is really hidden by row level security, and nothing here touches what the bot reads or writes.
--   custom_fields         +hidden (removing a box keeps the answers), +staff_can_see; everyone on the team reads, owner/admin write
--   contact_field_values  one answer per customer per box; visible only if you can see the customer AND the box

alter table public.custom_fields add column hidden boolean not null default false,
                                 add column staff_can_see boolean not null default true,
                                 add constraint custom_fields_label_len check (length(label) between 1 and 40),
                                 add constraint custom_fields_options_len check (cardinality(options) <= 30);
create unique index custom_fields_label_once on public.custom_fields(workspace_id, entity, lower(label));

drop policy custom_fields_all on public.custom_fields;
create policy custom_fields_read on public.custom_fields for select
  using (public.is_member(workspace_id) and (staff_can_see or public.can_serve(workspace_id)));
create policy custom_fields_write on public.custom_fields for all
  using (public.is_staff(workspace_id)) with check (public.is_staff(workspace_id));

create function public._custom_fields_limit() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not new.hidden and (select count(*) from custom_fields where workspace_id = new.workspace_id and entity = new.entity and not hidden and id <> new.id) >= 30 then
    raise exception 'That is the most boxes a page can have' using hint = 'too_many';
  end if;
  return new;
end $$;
revoke execute on function public._custom_fields_limit() from public, anon, authenticated;
create trigger custom_fields_limit before insert or update on public.custom_fields for each row execute function public._custom_fields_limit();

create table public.contact_field_values (
  contact_id   uuid not null references public.contacts(id) on delete cascade,
  field_id     uuid not null references public.custom_fields(id) on delete cascade,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  value        text not null check (length(value) between 1 and 500),
  updated_by   uuid default auth.uid() references auth.users(id) on delete set null,
  updated_at   timestamptz not null default now(),
  primary key (contact_id, field_id)
);
alter table public.contact_field_values enable row level security;
revoke all on public.contact_field_values from public, anon, authenticated;
grant select, insert, update, delete on public.contact_field_values to authenticated;
grant all on public.contact_field_values to service_role;

-- The subqueries run under the caller's own row level security, so "can see the customer and the box" needs no second copy of those rules.
create policy contact_field_values_all on public.contact_field_values for all
  using (exists (select 1 from public.contacts c where c.id = contact_id and c.workspace_id = contact_field_values.workspace_id)
     and exists (select 1 from public.custom_fields f where f.id = field_id and f.workspace_id = contact_field_values.workspace_id))
  with check (exists (select 1 from public.contacts c where c.id = contact_id and c.workspace_id = contact_field_values.workspace_id)
     and exists (select 1 from public.custom_fields f where f.id = field_id and f.workspace_id = contact_field_values.workspace_id));

create function public._contact_field_value_check() returns trigger language plpgsql set search_path = public as $$
declare f custom_fields;
begin
  select * into f from custom_fields where id = new.field_id;
  if (f.type = 'number' and new.value !~ '^-?[0-9]{1,12}(\.[0-9]{1,4})?$')
     or (f.type = 'date' and (new.value !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or new.value::date is null))
     or (f.type = 'select' and not new.value = any (f.options))
     or (f.type = 'checkbox' and new.value not in ('true', 'false')) then
    raise exception 'That answer does not fit this box' using hint = 'bad_value';
  end if;
  new.updated_at := now();
  return new;
end $$;
create trigger contact_field_values_check before insert or update on public.contact_field_values for each row execute function public._contact_field_value_check();
