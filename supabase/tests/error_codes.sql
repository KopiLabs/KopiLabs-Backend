-- Every raise of a recognised message carries its code, and the code reaches the caller. Rolls back.
begin;
do $$
declare r record; h text;
begin
  for r in select p.proname, c.msg, c.code from pg_proc p, (values ('Consent is required','consent_required'),('Not eligible for this level','not_eligible'),('Trial already used','trial_used'),('Unknown contact','unknown_contact'),('Your name is required','name_required'),('Student name is required','name_required'),('Parent name is required','name_required'),('Too many attempts, try again later','too_many_attempts'),('This chat is already an admin chat','already_admin'),('This link was already used','link_used'),('Only an admin chat can invite staff','not_admin_chat'),('Only an admin chat can remove staff','not_admin_chat'),('Unknown provider','unknown_provider'),('Too many open invites','too_many_invites'),('You cannot remove yourself','cannot_remove_self'),('Not allowed','not_allowed')) c(msg, code)
    where p.pronamespace = 'public'::regnamespace and position('raise exception ''' || c.msg || '''' in p.prosrc) > 0
      and position('raise exception ''' || c.msg || ''' using hint = ''' || c.code || '''' in p.prosrc) = 0
  loop
    raise exception 'FAIL: % raises "%" without hint %', r.proname, r.msg, r.code;
  end loop;

  begin
    perform public.web_book((select id from public.workspaces where slug = 'bright-minds'), null, now(), null, '', '91234567', null, 'Kid', null, null, true);
    raise exception 'FAIL: a blank name was accepted';
  exception when raise_exception then
    get stacked diagnostics h = pg_exception_hint;
    if sqlerrm <> 'Parent name is required' or h <> 'name_required' then raise exception 'FAIL: got % / %', sqlerrm, h; end if;
  end;
end $$;
select 'PASS' as result;
rollback;
