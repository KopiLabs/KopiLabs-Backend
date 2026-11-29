-- Shared-bot routing, codes, slugs, listing, and the column-privilege fixes. Rolls back; "PASS" = all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'admin@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a3', 'prov@test.invalid');
insert into public.workspaces(id, name, slug, listed) values ('10000000-0000-0000-0000-00000000000a', 'Bright Minds', 'bright-minds', true);
insert into public.workspaces(id, name) values ('10000000-0000-0000-0000-00000000000b', 'Glow Salon');   -- slug from trigger, unlisted
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'admin'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a3', 'provider');
select set_config('test.admin_code_a', (select admin_code from public.workspaces where id = '10000000-0000-0000-0000-00000000000a'), true);
select set_config('test.tutor_code_a', (select tutor_code from public.workspaces where id = '10000000-0000-0000-0000-00000000000a'), true);
-- A business's own bot (workspace fixed), used to check the start param is ignored there.
insert into public.channels(workspace_id, type, external_id) values ('10000000-0000-0000-0000-00000000000a', 'telegram', '777');

-- Slugs and constraints (as the table owner).
do $$ declare s1 text; s2 text; begin
  if (select slug from public.workspaces where id = '10000000-0000-0000-0000-00000000000b') <> 'glow-salon' then raise exception 'FAIL: slug from name'; end if;
  insert into public.workspaces(name) values ('Hello World!') returning slug into s1;
  insert into public.workspaces(name) values ('Hello World!') returning slug into s2;
  if s1 <> 'hello-world' or s2 = s1 or s2 not like 'hello-world-%' then raise exception 'FAIL: duplicate slug handling %, %', s1, s2; end if;
  begin insert into public.workspaces(name, slug) values ('X', 'Bad Slug'); raise exception 'FAIL: bad slug accepted';
  exception when check_violation then null; end;
  begin insert into public.workspaces(name, slug) values ('X', 'admin'); raise exception 'FAIL: reserved slug accepted';
  exception when check_violation then null; end;
  begin insert into public.workspaces(name, tutor_code) values ('X', current_setting('test.tutor_code_a')); raise exception 'FAIL: duplicate code accepted';
  exception when unique_violation then null; end;
end $$;

-- Bot (service role) flow.
set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$ declare p uuid; r record; admin_a text := current_setting('test.admin_code_a'); begin
  p := public.register_platform_channel('telegram', '900', '900:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE1');
  begin perform public.register_platform_channel('telegram', '777', '777:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE1'); raise exception 'FAIL: took over a workspace channel';
  exception when raise_exception then if sqlerrm not like 'This channel belongs%' then raise; end if; end;

  if (select mode from public.route_chat('telegram', '000', 'c1')) <> 'unknown_channel' then raise exception 'FAIL: unknown channel'; end if;
  if (select mode from public.route_chat('telegram', '900', 'c1')) <> 'ask' then raise exception 'FAIL: cold chat should ask'; end if;

  select * into r from public.route_chat('telegram', '900', 'c1', 'Bright-Minds');
  if r.mode <> 'workspace' or r.workspace_id <> '10000000-0000-0000-0000-00000000000a' or r.role <> 'parent' then raise exception 'FAIL: deep link'; end if;
  if (select workspace_id from public.route_chat('telegram', '900', 'c1')) <> '10000000-0000-0000-0000-00000000000a' then raise exception 'FAIL: not remembered'; end if;
  if (select mode from public.route_chat('telegram', '900', 'c2', 'no-such-place')) <> 'ask' then raise exception 'FAIL: bad deep link should ask'; end if;

  -- Search shows listed businesses only; a typed slug works for unlisted ones.
  if (select count(*) from public.search_workspaces('bright')) <> 1 then raise exception 'FAIL: search listed'; end if;
  if (select count(*) from public.search_workspaces('glow')) <> 0 then raise exception 'FAIL: unlisted business found by search'; end if;
  if (select count(*) from public.search_workspaces('b')) <> 0 then raise exception 'FAIL: 1-letter search allowed'; end if;
  if (select workspace_id from public.choose_workspace(p, 'c1', 'glow-salon')) <> '10000000-0000-0000-0000-00000000000b' then raise exception 'FAIL: choose unlisted by slug'; end if;
  if (select workspace_id from public.route_chat('telegram', '900', 'c1')) <> '10000000-0000-0000-0000-00000000000b' then raise exception 'FAIL: switch not remembered'; end if;
  if (select count(*) from public.chat_links where chat_id = 'c1') <> 2 or (select count(*) from public.chat_links where chat_id = 'c1' and is_current) <> 1
    then raise exception 'FAIL: one current business per chat'; end if;

  -- Unlock: admin code gives admin there; choosing the business again as a parent never downgrades.
  select * into r from public.unlock_role(p, 'c1', ' ' || lower(admin_a) || ' ');
  if r.workspace_id <> '10000000-0000-0000-0000-00000000000a' or r.role <> 'admin' then raise exception 'FAIL: admin unlock'; end if;
  if (select role from public.route_chat('telegram', '900', 'c1')) <> 'admin' then raise exception 'FAIL: admin role not kept'; end if;
  perform public.choose_workspace(p, 'c1', 'bright-minds');
  if (select role from public.chat_links where chat_id = 'c1' and workspace_id = '10000000-0000-0000-0000-00000000000a') <> 'admin' then raise exception 'FAIL: role downgraded'; end if;
  if (select role from public.unlock_role(p, 'c4', current_setting('test.tutor_code_a'))) <> 'tutor' then raise exception 'FAIL: tutor unlock'; end if;
  perform public.unlock_role(p, 'c1', current_setting('test.tutor_code_a'));     -- c1 is an admin chat at this point
  if (select role from public.chat_links where chat_id = 'c1' and workspace_id = '10000000-0000-0000-0000-00000000000a') <> 'admin'
    then raise exception 'FAIL: tutor code downgraded an admin chat'; end if;

  -- Lockout: 5 wrong codes, then even the right one is refused.
  for i in 1..5 loop
    if exists (select 1 from public.unlock_role(p, 'c3', 'WRONG' || i)) then raise exception 'FAIL: wrong code accepted'; end if;
  end loop;
  begin perform public.unlock_role(p, 'c3', admin_a); raise exception 'FAIL: lockout missing';
  exception when raise_exception then if sqlerrm not like 'Too many attempts%' then raise; end if; end;

  -- A business's own bot ignores the start param and always uses its workspace.
  select * into r from public.route_chat('telegram', '777', 'cx', 'glow-salon');
  if r.mode <> 'workspace' or r.workspace_id <> '10000000-0000-0000-0000-00000000000a' then raise exception 'FAIL: business bot routing'; end if;
  if exists (select 1 from public.choose_workspace((select id from public.channels where external_id = '777'), 'cx', 'glow-salon'))
    then raise exception 'FAIL: chat switched business on a business bot'; end if;
end $$;
reset role;

-- Browser roles: no plan self-upgrade, codes not readable, owner-only admin code, rotation.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ declare old_admin text := current_setting('test.admin_code_a'); c record; begin
  update public.workspaces set name = 'Bright Minds 2' where id = '10000000-0000-0000-0000-00000000000a';
  begin update public.workspaces set plan = 'pro' where id = '10000000-0000-0000-0000-00000000000a'; raise exception 'FAIL: owner changed plan';
  exception when insufficient_privilege then null; end;
  begin update public.workspaces set admin_code = 'MYCODE12345' where id = '10000000-0000-0000-0000-00000000000a'; raise exception 'FAIL: owner set own code';
  exception when insufficient_privilege then null; end;
  begin perform admin_code from public.workspaces; raise exception 'FAIL: admin_code readable';
  exception when insufficient_privilege then null; end;
  select * into c from public.workspace_codes('10000000-0000-0000-0000-00000000000a');
  if c.tutor_code is null or c.admin_code is null then raise exception 'FAIL: owner should see both codes'; end if;
  if (select count(*) from public.channels where workspace_id is null) <> 0 then raise exception 'FAIL: platform channel visible to staff'; end if;
  perform public.rotate_workspace_codes('10000000-0000-0000-0000-00000000000a');
  select * into c from public.workspace_codes('10000000-0000-0000-0000-00000000000a');
  if c.admin_code = old_admin or length(c.admin_code) <> 10 then raise exception 'FAIL: rotation'; end if;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ declare c record; begin
  select * into c from public.workspace_codes('10000000-0000-0000-0000-00000000000a');
  if c.tutor_code is null or c.admin_code is not null then raise exception 'FAIL: admin should see tutor code only'; end if;
  begin perform public.rotate_workspace_codes('10000000-0000-0000-0000-00000000000a'); raise exception 'FAIL: admin rotated codes';
  exception when raise_exception then if sqlerrm not like 'Only the owner%' then raise; end if; end;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a3"}';
do $$ begin
  begin perform public.workspace_codes('10000000-0000-0000-0000-00000000000a'); raise exception 'FAIL: provider read codes';
  exception when raise_exception then if sqlerrm not like 'Not allowed%' then raise; end if; end;
  begin perform public.route_chat('telegram', '900', 'c9'); raise exception 'FAIL: signed-in user called route_chat';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- Rotating the codes (done above by the owner) also sent every tutor/admin chat of that business back to parent.
do $$ begin
  if exists (select 1 from public.chat_links where workspace_id = '10000000-0000-0000-0000-00000000000a' and role in ('tutor','admin'))
    then raise exception 'FAIL: rotation kept staff chats'; end if;
  if (select role from public.chat_links where chat_id = 'c1' and workspace_id = '10000000-0000-0000-0000-00000000000a') <> 'parent'
    then raise exception 'FAIL: rotated chat should be a parent chat'; end if;
end $$;

select 'PASS' as result;
rollback;
