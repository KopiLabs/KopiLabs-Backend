-- bot_find_contact: one chat's parent contact in one business, read only; no row for an unknown chat (and none
-- created); the latest consent version; has_phone is a yes/no; another business or channel gives nothing;
-- browser roles can't call it. Rolls back; "PASS" = all held.
begin;
insert into public.workspaces(id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A'),
  ('10000000-0000-0000-0000-00000000000b', 'B');

set local role service_role;
select set_config('request.jwt.claims', '', true);
do $$
declare wa uuid := '10000000-0000-0000-0000-00000000000a'; wb uuid := '10000000-0000-0000-0000-00000000000b';
        n int; c uuid; r record;
begin
  -- An unknown chat: no row, and no contact created.
  select count(*) into n from public.contacts;
  if exists (select 1 from public.bot_find_contact(wa, 'telegram', '111')) then raise exception 'FAIL: unknown chat found'; end if;
  if (select count(*) from public.contacts) <> n then raise exception 'FAIL: a lookup created a contact'; end if;

  -- A placeholder: name Parent, no consent, no phone.
  c := public.bot_get_or_create_contact(wa, 'telegram', '111');
  select * into r from public.bot_find_contact(wa, 'telegram', '111');
  if r.id is distinct from c then raise exception 'FAIL: wrong contact %', r.id; end if;
  if r.name <> 'Parent' or r.consent_at is not null or r.consent_version <> '' or r.has_phone
    then raise exception 'FAIL: placeholder %', r; end if;

  -- After consent: the time and the latest version.
  perform public.bot_record_consent(wa, c, '1', 'telegram', 'h1');
  update public.consent_records set agreed_at = now() - interval '1 day' where contact_id = c;
  perform public.bot_record_consent(wa, c, '2', 'telegram', 'h2');
  select * into r from public.bot_find_contact(wa, 'telegram', '111');
  if r.consent_at is null or r.consent_version <> '2' then raise exception 'FAIL: consent %', r; end if;

  -- After a name and a phone: the name, and has_phone true (the number is not a column).
  perform public.bot_get_or_create_contact(wa, 'telegram', '111', 'Mrs Lee', '+6591234567');
  select * into r from public.bot_find_contact(wa, 'telegram', '111');
  if r.name <> 'Mrs Lee' or not r.has_phone then raise exception 'FAIL: name / phone %', r; end if;
  if exists (select 1 from pg_proc p, unnest(p.proargnames) a
              where p.proname = 'bot_find_contact' and a like '%phone%' and a <> 'has_phone')
    then raise exception 'FAIL: a phone column is returned'; end if;
  -- A phone of spaces counts as none.
  update public.contacts set phone = '  ' where id = c;
  if (select has_phone from public.bot_find_contact(wa, 'telegram', '111')) then raise exception 'FAIL: blank phone'; end if;

  -- The same chat in another business, or on another channel: nothing.
  if exists (select 1 from public.bot_find_contact(wb, 'telegram', '111')) then raise exception 'FAIL: found in B'; end if;
  if exists (select 1 from public.bot_find_contact(wa, 'whatsapp', '111')) then raise exception 'FAIL: other channel'; end if;
  -- B's own contact for the same chat id is B's, with B's consent only.
  c := public.bot_get_or_create_contact(wb, 'telegram', '111', 'Mr Tan');
  select * into r from public.bot_find_contact(wb, 'telegram', '111');
  if r.id is distinct from c or r.name <> 'Mr Tan' or r.consent_at is not null or r.consent_version <> ''
    then raise exception 'FAIL: B''s contact %', r; end if;

  -- A student with a chat id is not returned (parents only).
  insert into public.contacts(workspace_id, kind, name, channel, chat_id) values (wa, 'student', 'Ben', 'telegram', '222');
  if exists (select 1 from public.bot_find_contact(wa, 'telegram', '222')) then raise exception 'FAIL: student found'; end if;
end $$;
reset role;

-- Browser roles can't call it.
insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@test.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1"}';
do $$ begin
  begin perform public.bot_find_contact('10000000-0000-0000-0000-00000000000a', 'telegram', '111');
        raise exception 'FAIL: signed-in user called bot_find_contact';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
  begin perform public.bot_find_contact('10000000-0000-0000-0000-00000000000a', 'telegram', '111');
        raise exception 'FAIL: anon called bot_find_contact';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'PASS' as result;
rollback;
