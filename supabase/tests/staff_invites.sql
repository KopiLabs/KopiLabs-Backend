-- Personal staff invites: who can create them, single use, expiry, lockout, no plaintext code, listing, one-person revoke,
-- rotation cancelling unused invites. Rolls back; "PASS" means all held.
begin;
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.members(workspace_id, user_id, role) values ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner');
insert into public.providers(id, workspace_id, name) values
  ('20000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Ms Tan'),
  ('20000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-00000000000a', 'Mr Lim'),
  ('20000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'B Tutor');
insert into public.channels(id, workspace_id, type, external_id) values ('30000000-0000-0000-0000-000000000009', null, 'telegram', '900');
insert into public.chat_links(channel_id, chat_id, workspace_id, role, is_current) values
  ('30000000-0000-0000-0000-000000000009', 'adm',  '10000000-0000-0000-0000-00000000000a', 'admin',  true),
  ('30000000-0000-0000-0000-000000000009', 'adm2', '10000000-0000-0000-0000-00000000000a', 'admin',  false),
  ('30000000-0000-0000-0000-000000000009', 'par',  '10000000-0000-0000-0000-00000000000a', 'parent', false),
  ('30000000-0000-0000-0000-000000000009', 'admB', '10000000-0000-0000-0000-00000000000b', 'admin',  false);

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; t1 uuid := '20000000-0000-0000-0000-0000000000a1'; t2 uuid := '20000000-0000-0000-0000-0000000000a2';
        tb uuid := '20000000-0000-0000-0000-0000000000b1'; ch uuid := '30000000-0000-0000-0000-000000000009';
        code text; code2 text; r record; n int;
begin
  -- Who may create an invite.
  begin perform public.bot_create_staff_invite(ch, 'par', wa, 'tutor', t1); raise exception 'FAIL: parent chat created an invite';
  exception when raise_exception then if sqlerrm not like 'Only an admin chat%' then raise; end if; end;
  begin perform public.bot_create_staff_invite(ch, 'admB', wa, 'tutor', t1); raise exception 'FAIL: other business admin created an invite';
  exception when raise_exception then if sqlerrm not like 'Only an admin chat%' then raise; end if; end;
  begin perform public.bot_create_staff_invite(ch, 'adm', wa, 'tutor', tb); raise exception 'FAIL: invited another business tutor';
  exception when raise_exception then if sqlerrm not like 'Unknown provider%' then raise; end if; end;
  begin perform public.bot_create_staff_invite(ch, 'adm', wa, 'tutor', null); raise exception 'FAIL: invite without a tutor';
  exception when raise_exception then if sqlerrm not like 'Unknown provider%' then raise; end if; end;
  begin perform public.bot_create_staff_invite(ch, 'adm', wa, 'admin', t1); raise exception 'FAIL: admin invite created in the bot';
  exception when raise_exception then if sqlerrm not like 'Only tutor invites%' then raise; end if; end;

  -- A real invite: 16 chars, only its hash is stored.
  code := public.bot_create_staff_invite(ch, 'adm', wa, 'tutor', t1);
  if length(code) <> 16 or code <> upper(code) then raise exception 'FAIL: code shape %', code; end if;
  if exists (select 1 from public.staff_invites where code_hash = code or code_hash = lower(code)) then raise exception 'FAIL: plain code stored'; end if;
  if (select count(*) from public.staff_invites where code_hash = encode(sha256(convert_to(code, 'UTF8')), 'hex')) <> 1 then raise exception 'FAIL: hash missing'; end if;

  -- A new invite for the same tutor replaces the old unused one.
  code2 := public.bot_create_staff_invite(ch, 'adm', wa, 'tutor', t1);
  if code2 = code then raise exception 'FAIL: same code twice'; end if;
  if exists (select 1 from public.bot_use_staff_invite(ch, 'tutchat0', code)) then raise exception 'FAIL: replaced invite still works'; end if;
  if (select count(*) from public.staff_invites where provider_id = t1 and used_at is null) <> 1 then raise exception 'FAIL: more than one open invite per tutor'; end if;

  -- Using it (case and spaces do not matter): staff, already linked to that tutor.
  select * into r from public.bot_use_staff_invite(ch, 'tutchat', '  ' || lower(code2) || ' ');
  if r.workspace_id <> wa or r.role <> 'tutor' or r.provider_id <> t1 or r.provider_name <> 'Ms Tan' then raise exception 'FAIL: use invite'; end if;
  if (select provider_name from public.bot_my_provider(ch, 'tutchat', wa)) <> 'Ms Tan' then raise exception 'FAIL: not linked to the tutor'; end if;
  select * into r from public.route_chat('telegram', '900', 'tutchat');
  if r.mode <> 'workspace' or r.role <> 'tutor' or r.workspace_id <> wa then raise exception 'FAIL: route_chat does not see the new tutor'; end if;

  -- Single use, and wrong codes do not work.
  if exists (select 1 from public.bot_use_staff_invite(ch, 'someone-else', code2)) then raise exception 'FAIL: invite used twice'; end if;
  if exists (select 1 from public.bot_use_staff_invite(ch, 'someone-else', 'NOTAREALCODE0000')) then raise exception 'FAIL: wrong code accepted'; end if;
  if exists (select 1 from public.bot_use_staff_invite(ch, 'someone-else', '')) then raise exception 'FAIL: empty code accepted'; end if;

  -- Expiry.
  code := public.bot_create_staff_invite(ch, 'adm', wa, 'tutor', t2);
  update public.staff_invites set expires_at = now() - interval '1 hour' where provider_id = t2;
  if exists (select 1 from public.bot_use_staff_invite(ch, 'late-tutor', code)) then raise exception 'FAIL: expired invite worked'; end if;

  -- Lockout after 5 wrong tries, even with a valid code afterwards.
  code := public.bot_create_staff_invite(ch, 'adm', wa, 'tutor', t2);
  for n in 1..5 loop perform 1 from public.bot_use_staff_invite(ch, 'guesser', 'WRONGCODE' || n); end loop;
  begin perform public.bot_use_staff_invite(ch, 'guesser', code); raise exception 'FAIL: lockout missing';
  exception when raise_exception then if sqlerrm not like 'Too many attempts%' then raise; end if; end;

  -- An admin chat cannot be turned into a tutor chat by an invite (and the invite is not burned).
  if (select count(*) from public.staff_invites where provider_id = t2 and used_at is null) <> 1 then raise exception 'FAIL: setup'; end if;
  begin perform public.bot_use_staff_invite(ch, 'adm2', code); raise exception 'FAIL: admin chat downgraded by an invite';
  exception when raise_exception then if sqlerrm not like 'This chat is already an admin%' then raise; end if; end;
  if (select role from public.chat_links where chat_id = 'adm2') <> 'admin' then raise exception 'FAIL: admin role changed'; end if;
  if (select count(*) from public.staff_invites where provider_id = t2 and used_at is null) <> 1 then raise exception 'FAIL: invite burned by a refused use'; end if;

  -- Listing, then removing one person.
  if (select count(*) from public.bot_list_staff_chats(wa)) <> 3 then raise exception 'FAIL: staff list'; end if;   -- adm, adm2, tutchat
  if (select provider_name from public.bot_list_staff_chats(wa) where chat_id = 'tutchat') <> 'Ms Tan' then raise exception 'FAIL: staff list names'; end if;
  begin perform public.bot_revoke_staff_chat(wa, ch, 'par', ch, 'tutchat'); raise exception 'FAIL: parent chat removed staff';
  exception when raise_exception then if sqlerrm not like 'Only an admin chat%' then raise; end if; end;
  begin perform public.bot_revoke_staff_chat(wa, ch, 'admB', ch, 'tutchat'); raise exception 'FAIL: other business admin removed staff';
  exception when raise_exception then if sqlerrm not like 'Only an admin chat%' then raise; end if; end;
  begin perform public.bot_revoke_staff_chat(wa, ch, 'adm', ch, 'adm'); raise exception 'FAIL: removed self';
  exception when raise_exception then if sqlerrm not like 'You cannot remove yourself%' then raise; end if; end;
  if public.bot_revoke_staff_chat(wa, ch, 'adm', ch, 'nobody') then raise exception 'FAIL: removed a non-staff chat'; end if;
  if not public.bot_revoke_staff_chat(wa, ch, 'adm', ch, 'tutchat') then raise exception 'FAIL: revoke returned false'; end if;
  select * into r from public.route_chat('telegram', '900', 'tutchat');
  if r.role <> 'parent' then raise exception 'FAIL: revoked chat is still staff'; end if;
  if exists (select 1 from public.bot_my_provider(ch, 'tutchat', wa)) then raise exception 'FAIL: revoked chat still linked to the tutor'; end if;
  if (select count(*) from public.bot_list_staff_chats(wa)) <> 2 then raise exception 'FAIL: staff list after revoke'; end if;
end $$;
reset role;

-- Owner rotates the codes: unused invites are cancelled too.
do $$ begin
  insert into public.staff_invites(workspace_id, code_hash, provider_id) values
    ('10000000-0000-0000-0000-00000000000a', 'hash-that-is-unused', '20000000-0000-0000-0000-0000000000a2');
end $$;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.bot_create_staff_invite('30000000-0000-0000-0000-000000000009', 'adm', '10000000-0000-0000-0000-00000000000a');
    raise exception 'FAIL: signed-in user created an invite';
  exception when insufficient_privilege then null; end;
  perform public.rotate_workspace_codes('10000000-0000-0000-0000-00000000000a');
end $$;
reset role;
do $$ begin
  if exists (select 1 from public.staff_invites where workspace_id = '10000000-0000-0000-0000-00000000000a' and used_at is null)
    then raise exception 'FAIL: rotation kept unused invites'; end if;
end $$;

select 'PASS' as result;
rollback;
