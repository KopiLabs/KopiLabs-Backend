-- Blueprint p.5: attendance is attended / no-show / late-cancelled. late_cancelled was missing.
-- It does not block the time (bookable_times and book_service only treat confirmed/attended/no_show as live).
alter table public.bookings drop constraint bookings_status_check;
alter table public.bookings add constraint bookings_status_check
  check (status in ('confirmed','cancelled','attended','no_show','late_cancelled'));
