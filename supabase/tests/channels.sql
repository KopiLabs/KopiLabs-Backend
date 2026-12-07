-- channels: owner-only connect, tokens only via service role, workspace resolved from the channel.
-- Rolls back (including the Vault secrets); "PASS" means all held.
begin;
insert into auth.users(id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'ownerA@test.invalid'),
  ('00000000-0000-0000-0000-0000000000a2', 'adminA@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'ownerB@test.invalid'),
  ('00000000-0000-0000-0000-0000000000d1', 'stranger@test.invalid');
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');
insert into public.members(workspace_id, user_id, role) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'admin'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');

-- The shared bot, registered the way operations would (no workspace).
select public.register_platform_channel('telegram', '888', '888:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE1');

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ declare c uuid; c2 uuid; begin
  c := public.set_channel('10000000-0000-0000-0000-00000000000a', 'telegram', '123456789', '123456789:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE1');
  perform set_config('test.channel', c::text, true);
  -- Reconnecting the same bot updates in place, same row.
  c2 := public.set_channel('10000000-0000-0000-0000-00000000000a', 'telegram', '123456789', '123456789:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE2');
  if c2 <> c then raise exception 'FAIL: reconnect made a new row'; end if;
  if (select count(*) from public.channels) <> 1 then raise exception 'FAIL: owner cannot see own channel'; end if;
  -- The secret reference and webhook secret are not readable from the browser role.
  begin perform secret_id from public.channels; raise exception 'FAIL: secret_id readable';
  exception when insufficient_privilege then null; end;
  begin perform webhook_secret from public.channels; raise exception 'FAIL: webhook_secret readable';
  exception when insufficient_privilege then null; end;
  begin perform public.get_channel_token(c); raise exception 'FAIL: signed-in user got a token';
  exception when insufficient_privilege then null; end;
  begin perform public.set_channel('10000000-0000-0000-0000-00000000000a', 'telegram', '999', '123456789:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE1');
    raise exception 'FAIL: mismatched bot id accepted';
  exception when raise_exception then if sqlerrm not like 'Telegram bot id%' then raise; end if; end;
  -- The shared Kopi Labs bot (no workspace) cannot be taken over or have its token replaced by a business owner.
  begin perform public.set_channel('10000000-0000-0000-0000-00000000000a', 'telegram', '888', '888:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE9');
    raise exception 'FAIL: owner took over the shared bot';
  exception when raise_exception then if sqlerrm not like 'This channel is already%' then raise; end if; end;
end $$;

-- Admin cannot connect; stranger sees nothing.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2"}';
do $$ begin
  if (select count(*) from public.channels) <> 1 then raise exception 'FAIL: admin should see channel list'; end if;
  begin perform public.set_channel('10000000-0000-0000-0000-00000000000a', 'telegram', '555', '555:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE1');
    raise exception 'FAIL: admin connected a channel';
  exception when raise_exception then if sqlerrm not like 'Only the owner%' then raise; end if; end;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d1"}';
do $$ begin
  if (select count(*) from public.channels) <> 0 then raise exception 'FAIL: stranger sees channels'; end if;
end $$;

-- Another workspace cannot take over a connected bot.
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1"}';
do $$ begin
  begin perform public.set_channel('10000000-0000-0000-0000-00000000000b', 'telegram', '123456789', '123456789:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE3');
    raise exception 'FAIL: bot hijacked by another workspace';
  exception when raise_exception then if sqlerrm not like 'This channel is already%' then raise; end if; end;
end $$;

-- Service role: resolves workspace from the channel and reads the latest token.
reset role;
set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$ declare c uuid := current_setting('test.channel')::uuid; r record; begin
  select * into r from public.resolve_channel('telegram', '123456789');
  if r.workspace_id <> '10000000-0000-0000-0000-00000000000a' or r.channel_id <> c or length(r.webhook_secret) < 20
    then raise exception 'FAIL: resolve_channel'; end if;
  if public.get_channel_token(c) <> '123456789:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE2' then raise exception 'FAIL: token not the latest'; end if;
  if exists (select 1 from public.resolve_channel('telegram', 'nope')) then raise exception 'FAIL: unknown channel resolved'; end if;
  update public.channels set status = 'disabled' where id = c;
  if exists (select 1 from public.resolve_channel('telegram', '123456789')) or public.get_channel_token(c) is not null
    then raise exception 'FAIL: disabled channel still active'; end if;
  update public.channels set status = 'active' where id = c;
end $$;
reset role;

-- Owner removes it: row and Vault secret are gone.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin perform public.remove_channel(current_setting('test.channel')::uuid); end $$;
reset role;
do $$ begin
  if (select count(*) from public.channels where workspace_id is not null) <> 0 then raise exception 'FAIL: channel not removed'; end if;
  if (select count(*) from public.channels where workspace_id is null and external_id = '888') <> 1 then raise exception 'FAIL: shared bot was touched'; end if;
  if exists (select 1 from vault.secrets where name = 'channel:telegram:123456789') then raise exception 'FAIL: vault secret left behind'; end if;
end $$;

-- Kopi Labs (service role) can connect a centre's own bot; it still cannot take over a bot that belongs elsewhere.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
do $$
declare c uuid;
begin
  c := public.set_channel('10000000-0000-0000-0000-00000000000b', 'telegram', '777', '777:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE1');
  if (select workspace_id from public.resolve_channel('telegram', '777')) <> '10000000-0000-0000-0000-00000000000b' then raise exception 'FAIL: service role connect'; end if;
  begin perform public.set_channel('10000000-0000-0000-0000-00000000000b', 'telegram', '888', '888:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE4');
    raise exception 'FAIL: service role took over the shared bot';
  exception when raise_exception then if sqlerrm not like 'This channel is already%' then raise; end if; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
