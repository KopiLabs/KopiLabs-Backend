-- Sample data for LOCAL development only (applied by `supabase db reset`). Everything here is made up.
-- Two businesses so multi-business behaviour can be tried:
--   bright-minds  tuition, listed in bot search, unlock codes TUTOR2027 / ADMIN2027
--   glow-salon    salon, NOT listed (reachable only by its link or by typing the handle)
-- Plus a registered shared bot so route_chat works. Replace its token with your real BotFather token by calling
--   select public.register_platform_channel('telegram', '<bot id>', '<bot id>:<token>');

-- `settings` mirrors what create_workspace() writes for a new business (a missing key means the default).
insert into public.workspaces(id, name, short_name, address, phone, hours, slug, listed, tutor_code, admin_code, settings) values
  ('10000000-0000-0000-0000-000000000001', 'Bright Minds Learning Centre', 'Bright Minds',
   '123 Tampines Street 11, #02-45, Singapore 521123', '+65 6123 4567', 'Mon-Fri 3pm-8pm, Sat 9am-1pm',
   'bright-minds', true, 'TUTOR2027', 'ADMIN2027',
   '{"levels":["P1-P3","P4-P6","Sec 1-2","Sec 3-4","JC"],"cancel_cutoff_hours":24,"reminders_hours":[24,2],
     "daily_summary_time":"08:00","buffer_between_bookings_min":10,"trial_times":["Weekday afternoon","Weekday evening","Saturday","Sunday"],"ai_enabled":false}');

insert into public.workspaces(id, name, short_name, type, template, labels, slug, listed) values
  ('10000000-0000-0000-0000-000000000002', 'Glow Salon', 'Glow', 'business', 'salon',
   '{"provider":"Stylist","contact":"Client","booking":"Appointment"}', 'glow-salon', false);

insert into public.subjects(workspace_id, code, name, sort) values
  ('10000000-0000-0000-0000-000000000001', 'math', 'Mathematics', 1),
  ('10000000-0000-0000-0000-000000000001', 'eng',  'English', 2),
  ('10000000-0000-0000-0000-000000000001', 'sci',  'Science', 3);

-- Subject and level live in the service name (blueprint p.5: a service has a name, length, price and who can deliver it).
insert into public.services(id, workspace_id, name, duration_min, price_cents, capacity) values
  ('50000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'Trial class (any subject)', 60, 0,     1),
  ('50000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', 'Primary Maths',            60, 7000,  1),
  ('50000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000001', 'Primary English',          60, 7000,  1),
  ('50000000-0000-0000-0000-000000000004', '10000000-0000-0000-0000-000000000001', 'Primary Science',          60, 7000,  1),
  ('50000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000001', 'Secondary Maths',          90, 10000, 1),
  ('50000000-0000-0000-0000-000000000006', '10000000-0000-0000-0000-000000000001', 'Secondary English',        90, 10000, 1),
  ('50000000-0000-0000-0000-000000000007', '10000000-0000-0000-0000-000000000001', 'Secondary Science',        90, 10000, 1),
  ('50000000-0000-0000-0000-000000000008', '10000000-0000-0000-0000-000000000001', 'Secondary Maths small group (4)', 90, 4500, 4),
  ('50000000-0000-0000-0000-000000000009', '10000000-0000-0000-0000-000000000002', 'Haircut',                  45, 5000,  1);

insert into public.providers(id, workspace_id, name, subjects, levels) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'Ms Tan',   '{math}', '{P4-P6,Sec 1-2,Sec 3-4}'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', 'Mr Lim',   '{sci}',  '{P4-P6,Sec 1-2,Sec 3-4,JC}'),
  ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000001', 'Mrs Wong', '{eng}',  '{P1-P3,P4-P6,Sec 1-2}'),
  ('20000000-0000-0000-0000-000000000009', '10000000-0000-0000-0000-000000000002', 'Stylist Amy', '{}', '{}');

-- Who delivers what: everyone does the trial class; Ms Tan all Maths, Mrs Wong all English, Mr Lim all Science. Amy does the haircut.
insert into public.provider_services(provider_id, service_id)
  select p.id, s.id from public.providers p join public.services s on s.workspace_id = p.workspace_id
  where p.workspace_id = '10000000-0000-0000-0000-000000000001'
    and (s.name like 'Trial class%'
         or (p.name = 'Ms Tan'   and s.name like '%Maths%')
         or (p.name = 'Mrs Wong' and s.name like '%English%')
         or (p.name = 'Mr Lim'   and s.name like '%Science%'))
  union all
  select p.id, s.id from public.providers p join public.services s on s.workspace_id = p.workspace_id
  where p.workspace_id = '10000000-0000-0000-0000-000000000002';

-- Weekly hours: Mon-Fri 15:00-20:00, Sat 09:00-13:00 for the tuition tutors; Amy Tue-Sat 10:00-19:00.
insert into public.availability_rules(workspace_id, provider_id, weekday, start_time, end_time)
  select p.workspace_id, p.id, w, '15:00'::time, '20:00'::time
  from public.providers p cross join generate_series(1, 5) w where p.workspace_id = '10000000-0000-0000-0000-000000000001'
  union all
  select p.workspace_id, p.id, 6, '09:00'::time, '13:00'::time
  from public.providers p where p.workspace_id = '10000000-0000-0000-0000-000000000001'
  union all
  select p.workspace_id, p.id, w, '10:00'::time, '19:00'::time
  from public.providers p cross join generate_series(2, 6) w where p.workspace_id = '10000000-0000-0000-0000-000000000002';

insert into public.faq(workspace_id, title, keywords, answer, sort) values
  ('10000000-0000-0000-0000-000000000001', 'Fees', '{fee,fees,price,cost,how much}',
   E'Monthly fees (4 lessons):\n- Primary: $280\n- Secondary: $340\n- JC: $420\nOne-time registration fee: $50 (waived for trial sign-ups this month).', 1),
  ('10000000-0000-0000-0000-000000000001', 'Location & hours', '{where,location,address,hours,open}',
   '123 Tampines Street 11, #02-45. Mon-Fri 3pm-8pm, Sat 9am-1pm.', 2),
  ('10000000-0000-0000-0000-000000000001', 'Online lessons', '{online,zoom,remote}',
   'Yes, most lessons can be taken online. Choose "online" when you book.', 3);

-- The shared bot. Fake token: replace before talking to Telegram.
select public.register_platform_channel('telegram', '123456789', '123456789:AAFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE1');

-- The seed's trial lesson is flagged for "Book a trial" (one per child).
update public.services set is_trial = true where name like 'Trial class%';
