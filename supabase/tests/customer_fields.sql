-- customer_fields: owner/admin define boxes, others can't; a box hidden from staff and its answers are invisible to staff; staff fill in
-- only their own customers; answers are type-checked; another business sees and writes nothing; 30-box limit, no duplicate names.
-- Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'front-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a3', 'tutor-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'owner-b@test.invalid');
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000a', 'A'), ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'front_desk'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a3', 'provider'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');
insert into public.providers(id, workspace_id, name, user_id) values
  ('20000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'P', '00000000-0000-0000-0000-0000000000a3');
insert into public.contacts(id, workspace_id, kind, name) values
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'parent', 'Served'),
  ('40000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'parent', 'Not served'),
  ('40000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'parent', 'Other business');
insert into public.bookings(workspace_id, provider_id, parent_contact_id, status, source, mode, start_at, end_at, student_name)
values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000001', 'confirmed', 'crm', 'centre',
        now() + interval '1 day', now() + interval '25 hours', 'X');

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a';
begin
  insert into public.custom_fields(id, workspace_id, entity, key, label, type, options) values
    ('50000000-0000-0000-0000-000000000001', w, 'contact', 'school', 'School', 'text', '{}'),
    ('50000000-0000-0000-0000-000000000002', w, 'contact', 'size', 'Size', 'select', '{S,M}');
  insert into public.custom_fields(id, workspace_id, entity, key, label, type, staff_can_see) values
    ('50000000-0000-0000-0000-000000000003', w, 'contact', 'fee', 'Fee notes', 'number', false);
  begin insert into public.custom_fields(workspace_id, entity, key, label) values (w, 'contact', 'x', 'SCHOOL'); raise exception 'FAIL: duplicate name';
  exception when unique_violation then null; end;
  insert into public.contact_field_values(contact_id, field_id, workspace_id, value) values
    ('40000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000001', w, 'Hilltop'),
    ('40000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000003', w, '12.50'),
    ('40000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000001', w, 'Riverside');
  begin insert into public.contact_field_values(contact_id, field_id, workspace_id, value) values ('40000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000002', w, 'XL'); raise exception 'FAIL: not a listed choice';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin update public.contact_field_values set value = 'abc' where field_id = '50000000-0000-0000-0000-000000000003'; raise exception 'FAIL: text in a number box';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin insert into public.contact_field_values(contact_id, field_id, workspace_id, value) values ('40000000-0000-0000-0000-00000000000b', '50000000-0000-0000-0000-000000000001', w, 'x'); raise exception 'FAIL: another business customer';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.custom_fields(workspace_id, entity, key, label) select w, 'contact', 'k' || g, 'Box ' || g from generate_series(1, 40) g;
    raise exception 'FAIL: more than 30 boxes';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;

-- front desk: sees all boxes, fills in, can't define
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a'; n int;
begin
  if (select count(*) from public.custom_fields) <> 3 or (select count(*) from public.contact_field_values) <> 3 then raise exception 'FAIL: front desk view'; end if;
  insert into public.contact_field_values(contact_id, field_id, workspace_id, value) values ('40000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000002', w, 'M');
  begin insert into public.custom_fields(workspace_id, entity, key, label) values (w, 'contact', 'no', 'No'); raise exception 'FAIL: front desk added a box';
  exception when insufficient_privilege then null; end;
  update public.custom_fields set label = 'Changed'; get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: front desk renamed a box'; end if;
end $$;

-- staff: no private box or its answers, only their own customer
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a3"}';
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a';
begin
  if (select count(*) from public.custom_fields) <> 2 then raise exception 'FAIL: staff saw the private box'; end if;
  if exists (select 1 from public.contact_field_values where field_id = '50000000-0000-0000-0000-000000000003') then raise exception 'FAIL: staff saw a private answer'; end if;
  if exists (select 1 from public.contact_field_values where contact_id = '40000000-0000-0000-0000-000000000002') then raise exception 'FAIL: staff saw another customer'; end if;
  update public.contact_field_values set value = 'Hilltop High' where contact_id = '40000000-0000-0000-0000-000000000001' and field_id = '50000000-0000-0000-0000-000000000001';
  begin insert into public.contact_field_values(contact_id, field_id, workspace_id, value) values ('40000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000002', w, 'S'); raise exception 'FAIL: staff wrote another customer';
  exception when insufficient_privilege then null; end;
end $$;

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$
begin
  if (select count(*) from public.custom_fields) <> 0 or (select count(*) from public.contact_field_values) <> 0 then raise exception 'FAIL: B saw A'; end if;
end $$;
reset role;
select 'PASS' as result;
rollback;
