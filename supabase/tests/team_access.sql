-- team_access: invites (owner/admin only; admin invites owner-only; one email, one use, expiry, revoke, replace), the join page
-- preview, accepting (email must match; links the tutor profile), role changes and removal (owner locked, admins owner-only,
-- not yourself, clean-up), another business untouched. Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'front-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a3', 'tutor-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a4', 'admin-a@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a5', 'new-tutor@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a6', 'someone-else@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a7', 'new-front@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'owner-b@test.invalid');
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'front_desk'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a3', 'provider'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a4', 'admin'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');
insert into public.providers(id, workspace_id, name, user_id) values
  ('20000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Tutor A', '00000000-0000-0000-0000-0000000000a3'),
  ('20000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000a', 'New tutor', null);
insert into public.contacts(id, workspace_id, kind, name, assigned_to) values
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'parent', 'Mine', '00000000-0000-0000-0000-0000000000a2');

create temp table keep(k text primary key, v text);
grant all on keep to authenticated, anon;

-- Owner of A: invites.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$
declare t text; t2 text;
begin
  t := public.create_team_invite('10000000-0000-0000-0000-00000000000a', ' New-Tutor@Test.Invalid ', 'provider', '20000000-0000-0000-0000-00000000000b');
  if length(t) <> 64 then raise exception 'FAIL: secret should be 64 characters'; end if;
  insert into keep values ('tutor', t);
  if (select email from public.team_invites where workspace_id = '10000000-0000-0000-0000-00000000000a') <> 'new-tutor@test.invalid' then
    raise exception 'FAIL: email not lower-cased and trimmed';
  end if;
  begin perform public.team_invite_preview(t); exception when others then raise exception 'FAIL: preview'; end;
  -- the secret and its hash are not readable through the table
  begin perform token_hash from public.team_invites; raise exception 'FAIL: hash column readable';
  exception when insufficient_privilege then null; end;
  insert into keep values ('admin', public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'someone-else@test.invalid', 'admin'));
  begin perform public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'front-a@test.invalid', 'front_desk');
    raise exception 'FAIL: invited someone already on the team';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'not-an-email', 'front_desk');
    raise exception 'FAIL: bad email accepted';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'x@test.invalid', 'owner');
    raise exception 'FAIL: invited an owner';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'y@test.invalid', 'provider', '20000000-0000-0000-0000-00000000000a');
    raise exception 'FAIL: linked a tutor profile that already has a login';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  -- a second invite to the same email replaces the first
  t2 := public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'new-tutor@test.invalid', 'provider', '20000000-0000-0000-0000-00000000000b');
  insert into keep values ('tutor2', t2);
  if (select state from public.team_invite_preview(t)) <> 'revoked' then raise exception 'FAIL: old invite should be revoked'; end if;
  if (select state from public.team_invite_preview(t2)) <> 'open' then raise exception 'FAIL: new invite should be open'; end if;
  if (select email_hint from public.team_invite_preview(t2)) <> 'n***@test.invalid' then raise exception 'FAIL: masked email'; end if;
  -- B's owner can't see A's invites; checked below.
end $$;

-- Front desk, staff and a stranger can't invite or see invites; an admin can't invite an admin.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$
begin
  begin perform public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'z@test.invalid', 'front_desk');
    raise exception 'FAIL: front desk invited someone';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  if (select count(*) from public.team_invites) <> 0 then raise exception 'FAIL: front desk saw invites'; end if;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a4"}';
do $$
begin
  perform public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'z@test.invalid', 'front_desk');
  begin perform public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'zz@test.invalid', 'admin');
    raise exception 'FAIL: admin invited an admin';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$
begin
  if (select count(*) from public.team_invites) <> 0 then raise exception 'FAIL: B saw A''s invites'; end if;
  begin perform public.create_team_invite('10000000-0000-0000-0000-00000000000a', 'q@test.invalid', 'front_desk');
    raise exception 'FAIL: B invited into A';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;

-- Someone not logged in sees the preview only.
set local request.jwt.claims = '';
reset role;
set local role anon;
do $$
declare t text := (select v from keep where k = 'tutor2');
begin
  if (select business from public.team_invite_preview(t)) <> 'A' then raise exception 'FAIL: anon preview'; end if;
  begin perform public.accept_team_invite(t); raise exception 'FAIL: anon accepted';
  exception when insufficient_privilege then null; end;
  if (select count(*) from public.team_invite_preview('nonsense')) <> 0 then raise exception 'FAIL: preview of nonsense'; end if;
end $$;
reset role;
-- The stored value is a hash, never the secret itself.
do $$
begin
  if exists (select 1 from public.team_invites where token_hash in (select v from keep)) then raise exception 'FAIL: secret stored in clear'; end if;
  if (select count(*) from public.team_invites where token_hash = public._invite_hash((select v from keep where k = 'tutor2'))) <> 1 then raise exception 'FAIL: hash lookup'; end if;
end $$;

-- Accepting: wrong email, then the right one; links the tutor profile; can't be used twice.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a6"}';
do $$
declare t text := (select v from keep where k = 'tutor2');
begin
  if public.accept_team_invite(t) <> 'wrong_email' then raise exception 'FAIL: wrong email should be refused'; end if;
  if public.accept_team_invite('nonsense') <> 'not_found' then raise exception 'FAIL: nonsense token'; end if;
  if public.accept_team_invite((select v from keep where k = 'tutor')) <> 'revoked' then raise exception 'FAIL: revoked invite accepted'; end if;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a5"}';
do $$
declare t text := (select v from keep where k = 'tutor2');
begin
  if public.accept_team_invite(t) <> 'joined' then raise exception 'FAIL: should join'; end if;
  if (select role from public.members where user_id = '00000000-0000-0000-0000-0000000000a5') <> 'provider' then raise exception 'FAIL: role'; end if;
  if (select user_id from public.providers where id = '20000000-0000-0000-0000-00000000000b') <> '00000000-0000-0000-0000-0000000000a5' then
    raise exception 'FAIL: tutor profile not linked';
  end if;
  if public.accept_team_invite(t) <> 'used' then raise exception 'FAIL: reuse should say used'; end if;
end $$;
reset role;

-- Expiry.
update public.team_invites set expires_at = now() - interval '1 minute' where email = 'someone-else@test.invalid';
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a6"}';
do $$
begin
  if public.accept_team_invite((select v from keep where k = 'admin')) <> 'expired' then raise exception 'FAIL: expired invite accepted'; end if;
end $$;

-- Roles and removal as the owner of A.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a';
begin
  if public.set_member_role(w, '00000000-0000-0000-0000-0000000000a2', 'admin') <> 'changed' then raise exception 'FAIL: owner promoting'; end if;
  perform public.set_member_role(w, '00000000-0000-0000-0000-0000000000a2', 'front_desk');
  begin perform public.set_member_role(w, '00000000-0000-0000-0000-0000000000a1', 'admin');
    raise exception 'FAIL: changed own role';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.set_member_role(w, '00000000-0000-0000-0000-0000000000a2', 'owner');
    raise exception 'FAIL: made someone owner';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.remove_member(w, '00000000-0000-0000-0000-0000000000a1');
    raise exception 'FAIL: removed self';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.set_member_role('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'admin');
    raise exception 'FAIL: touched another business';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;

-- An admin can't change or remove another admin or the owner; can change front desk.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a4"}';
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a';
begin
  begin perform public.set_member_role(w, '00000000-0000-0000-0000-0000000000a2', 'admin');
    raise exception 'FAIL: admin made an admin';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin perform public.remove_member(w, '00000000-0000-0000-0000-0000000000a1');
    raise exception 'FAIL: admin removed the owner';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
  if public.set_member_role(w, '00000000-0000-0000-0000-0000000000a3', 'front_desk') <> 'changed' then raise exception 'FAIL: admin changing staff'; end if;
  perform public.set_member_role(w, '00000000-0000-0000-0000-0000000000a3', 'provider');
end $$;

-- Front desk can't change roles.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$
begin
  begin perform public.set_member_role('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a3', 'admin');
    raise exception 'FAIL: front desk changed a role';
  exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; end;
end $$;

-- Removal cleans up: the front desk member was the account owner of a customer; the new tutor has a profile.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$
declare w uuid := '10000000-0000-0000-0000-00000000000a';
begin
  if public.remove_member(w, '00000000-0000-0000-0000-0000000000a2') <> 'removed' then raise exception 'FAIL: remove'; end if;
  if exists (select 1 from public.members where user_id = '00000000-0000-0000-0000-0000000000a2') then raise exception 'FAIL: still a member'; end if;
  if (select assigned_to from public.contacts where id = '40000000-0000-0000-0000-000000000001') is not null then raise exception 'FAIL: account owner not cleared'; end if;
  perform public.remove_member(w, '00000000-0000-0000-0000-0000000000a5');
  if (select user_id from public.providers where id = '20000000-0000-0000-0000-00000000000b') is not null then raise exception 'FAIL: tutor link not cleared'; end if;
  -- cancel an invite
  perform public.revoke_team_invite((select id from public.team_invites where email = 'z@test.invalid'));
  if (select revoked_at from public.team_invites where email = 'z@test.invalid') is null then raise exception 'FAIL: revoke'; end if;
end $$;
reset role;

select 'PASS' as result;
rollback;
