-- Templates (blueprint p.7-8): picking one fills labels, starter services and defaults.
-- Everything stays editable afterwards; the code is the same for every workspace.
-- Same signature as before, so create or replace is safe.
-- shortcut: starter prices are 0 (each business sets its own fees); pipelines/fields per template come with the leads module.

create or replace function public.create_workspace(p_name text, p_type text default 'business', p_template text default 'tuition')
returns uuid language plpgsql security definer set search_path = public as $$
declare w uuid; prov uuid;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  if p_type not in ('business','solo') or p_template not in ('tuition','salon','clinic')
    then raise exception 'Unknown type or template'; end if;

  insert into workspaces(name, short_name, type, template, labels, settings) values (
    p_name, p_name, p_type, p_template,
    case p_template
      when 'tuition' then '{"provider":"Tutor","contact":"Student","booking":"Lesson"}'::jsonb
      when 'salon'   then '{"provider":"Stylist","contact":"Client","booking":"Appointment"}'::jsonb
      else                '{"provider":"Practitioner","contact":"Patient","booking":"Appointment"}'::jsonb
    end,
    jsonb_build_object(
      'levels', jsonb_build_array('P1-P3','P4-P6','Sec 1-2','Sec 3-4','JC'),
      'slot_times', jsonb_build_array('09:00','10:30','13:00','14:30','16:00','17:30','19:00','20:30'),
      'durations_min', jsonb_build_array(60,90,120),
      'days_ahead', 14, 'cancel_cutoff_hours', 24,
      'reminders_hours', jsonb_build_array(24,2), 'daily_summary_time', '08:00',
      'trial_times', jsonb_build_array('Weekday afternoon','Weekday evening','Saturday','Sunday'),
      'ai_enabled', false))
  returning id into w;

  insert into members(workspace_id, user_id, role) values (w, auth.uid(), 'owner');
  if p_type = 'solo' then
    insert into providers(workspace_id, name, user_id) values (w, p_name, auth.uid()) returning id into prov;
  end if;

  -- Starter services: name, minutes, buffer, capacity, mode.
  insert into services(workspace_id, name, duration_min, buffer_min, capacity, mode)
  select w, v.name, v.mins, v.buf, v.cap, v.mode
  from (values
    ('tuition', 'Trial class',        60,  0, 1, 'in_person'),
    ('tuition', '60-minute lesson',   60,  0, 1, 'in_person'),
    ('tuition', '90-minute lesson',   90,  0, 1, 'in_person'),
    ('tuition', '120-minute lesson', 120,  0, 1, 'in_person'),
    ('salon',   'Haircut',            45, 10, 1, 'in_person'),
    ('salon',   'Colour',            120, 10, 1, 'in_person'),
    ('salon',   'Facial',             60, 10, 1, 'in_person'),
    ('clinic',  'Consultation',       30, 10, 1, 'in_person'),
    ('clinic',  'Treatment session',  45, 10, 1, 'in_person'),
    ('clinic',  'Follow-up',          20,  5, 1, 'in_person')
  ) as v(tpl, name, mins, buf, cap, mode)
  where v.tpl = p_template;

  -- A solo provider offers every starter service from day one.
  if prov is not null then
    insert into provider_services(provider_id, service_id)
    select prov, id from services where workspace_id = w;
  end if;

  if p_template = 'tuition' then
    insert into subjects(workspace_id, code, name, sort) values
      (w,'math','Mathematics',1),(w,'eng','English',2),(w,'sci','Science',3),(w,'chi','Chinese',4);
  end if;

  insert into faq(workspace_id, title, keywords, answer, sort) values
    (w,'💰 Fees', array['fee','fees','price','cost','how much'], 'Please ask us about fees.', 1),
    (w,'📍 Location & hours', array['where','location','address','hours','open'], 'Edit this answer in Settings → FAQ.', 2);
  return w;
end $$;
