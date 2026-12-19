-- customer_record: account owner (same business only, front desk/admin/owner set it, staff can't), marketing consent (its time
-- follows the switch, staff can't flip it), source, follow-ups (front desk all, staff only on their own customers, never another
-- business), documents table scope, the team list for members only. Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'front-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a3', 'tutor-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'front-b@test.invalid'),
  ('00000000-0000-0000-0000-0000000000c1', 'nobody@test.invalid');
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'front_desk'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a3', 'provider'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'front_desk');
insert into public.providers(id, workspace_id, name, user_id) values
  ('20000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Tutor A', '00000000-0000-0000-0000-0000000000a3'),
  ('20000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000a', 'Other tutor', null);
insert into public.contacts(id, workspace_id, kind, name) values
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mine'),
  ('40000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'parent', 'Not mine'),
  ('40000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000b', 'parent', 'B customer');
insert into public.bookings(id, workspace_id, provider_id, parent_contact_id, student_name, start_at, end_at) values
  ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000a',
   '40000000-0000-0000-0000-000000000001', 'k', '2027-01-04 02:00+00', '2027-01-04 03:00+00'),
  ('30000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000b',
   '40000000-0000-0000-0000-000000000002', 'k', '2027-01-04 04:00+00', '2027-01-04 05:00+00');

-- Front desk of A.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$
declare t timestamptz;
begin
  update public.contacts set assigned_to = '00000000-0000-0000-0000-0000000000a1', source = 'walk_in'
   where id = '40000000-0000-0000-0000-000000000001';
  if not found then raise exception 'FAIL: front desk could not set account owner and source'; end if;
  begin
    update public.contacts set assigned_to = '00000000-0000-0000-0000-0000000000b1' where id = '40000000-0000-0000-0000-000000000001';
    raise exception 'FAIL: an account owner from another business was accepted';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin
    update public.contacts set source = 'telepathy' where id = '40000000-0000-0000-0000-000000000001';
    raise exception 'FAIL: a made-up source was accepted';
  exception when check_violation then null; end;
  update public.contacts set marketing_ok = true where id = '40000000-0000-0000-0000-000000000001';
  select marketing_ok_at into t from public.contacts where id = '40000000-0000-0000-0000-000000000001';
  if t is null then raise exception 'FAIL: marketing time not recorded'; end if;
  update public.contacts set marketing_ok = false where id = '40000000-0000-0000-0000-000000000001';
  if (select marketing_ok_at from public.contacts where id = '40000000-0000-0000-0000-000000000001') is not null then
    raise exception 'FAIL: marketing time not cleared';
  end if;

  insert into public.follow_ups(workspace_id, contact_id, title, due_at) values
    ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000002', 'Call about trial', '2027-01-10 01:00+00');
  update public.follow_ups set done_at = now() where title = 'Call about trial';
  if not found then raise exception 'FAIL: front desk could not finish a follow-up'; end if;
  begin
    insert into public.follow_ups(workspace_id, contact_id, title, due_at) values
      ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000003', 'wrong business', now());
    raise exception 'FAIL: follow-up on another business''s customer';
  exception when insufficient_privilege then null; end;
  if (select count(*) from public.team_names('10000000-0000-0000-0000-00000000000a')) <> 3 then raise exception 'FAIL: team list'; end if;
  if (select count(*) from public.team_names('10000000-0000-0000-0000-00000000000b')) <> 0 then raise exception 'FAIL: team list of another business'; end if;
  insert into public.contact_files(workspace_id, contact_id, path, name, size_bytes, content_type) values
    ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000001',
     '10000000-0000-0000-0000-00000000000a/40000000-0000-0000-0000-000000000001/f1-form.pdf', 'form.pdf', 1000, 'application/pdf');
  if not public.can_serve_path('10000000-0000-0000-0000-00000000000a/x/y.pdf') then raise exception 'FAIL: own path refused'; end if;
  if public.can_serve_path('10000000-0000-0000-0000-00000000000b/x/y.pdf') then raise exception 'FAIL: other business path allowed'; end if;
  if public.can_serve_path('not-a-uuid/x') then raise exception 'FAIL: junk path allowed'; end if;
end $$;

-- Staff (provider): follow-ups on their own customer only; cannot change account owner or marketing consent; no documents.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a3"}';
do $$
begin
  insert into public.follow_ups(workspace_id, contact_id, title, due_at) values
    ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000001', 'Send report', '2027-01-12 01:00+00');
  begin
    insert into public.follow_ups(workspace_id, contact_id, title, due_at) values
      ('10000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-000000000002', 'stranger', now());
    raise exception 'FAIL: staff made a follow-up on a stranger customer';
  exception when insufficient_privilege then null; end;
  if (select count(*) from public.follow_ups) <> 1 then raise exception 'FAIL: staff should see only their own follow-up'; end if;
  update public.follow_ups set done_at = now() where title = 'Send report';
  if not found then raise exception 'FAIL: staff could not finish their follow-up'; end if;
  begin
    update public.contacts set assigned_to = '00000000-0000-0000-0000-0000000000a3' where id = '40000000-0000-0000-0000-000000000001';
    raise exception 'FAIL: staff changed the account owner';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin
    update public.contacts set marketing_ok = true where id = '40000000-0000-0000-0000-000000000001';
    raise exception 'FAIL: staff flipped marketing consent';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  update public.contacts set name = 'Mine renamed' where id = '40000000-0000-0000-0000-000000000001';
  if not found then raise exception 'FAIL: staff could no longer edit their own customer'; end if;
  if (select count(*) from public.contact_files) <> 0 then raise exception 'FAIL: staff saw documents'; end if;
  if (select count(*) from public.team_names('10000000-0000-0000-0000-00000000000a')) <> 3 then raise exception 'FAIL: staff team list'; end if;
end $$;

-- Another business, and someone in no business, see nothing of A.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$
begin
  if (select count(*) from public.follow_ups) <> 0 then raise exception 'FAIL: B saw A''s follow-ups'; end if;
  if (select count(*) from public.contact_files) <> 0 then raise exception 'FAIL: B saw A''s documents'; end if;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c1"}';
do $$
begin
  if (select count(*) from public.team_names('10000000-0000-0000-0000-00000000000a')) <> 0 then raise exception 'FAIL: outsider read the team'; end if;
end $$;
reset role;

select 'PASS' as result;
rollback;
