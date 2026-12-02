# Web contract (public booking page)

What the booking page's **server** may call. Same rules as `BOT_CONTRACT.md` §1: HTTP RPC with the service role key, which lives only
on the server (Next.js route handlers / server actions), never in the browser. The browser talks to our own server routes; those add
rate limiting and call these functions. Dates `YYYY-MM-DD`, timestamps ISO-8601 with offset. Our refusals are HTTP 400 with the message shown.

The server side of this contract is implemented in `web/` (Next.js JSON endpoints under `/api`, dummy unstyled pages): see `web/README.md`. The UI calls those endpoints; it never calls the database directly.

URL shape: `book.kopilabs.sg/<slug>` (slug = the business handle). Steps: business -> service -> tutor or "anyone" -> time -> your details -> confirm.

| Function | Returns | Notes |
|---|---|---|
| `web_get_business(p_slug)` | `[{workspace_id, name, short_name, address, phone, hours, timezone, labels, branding, levels, cancel_cutoff_hours}]` | Empty = unknown handle (404). Use `labels` for wording (Tutor/Stylist, Lesson/Appointment), `branding` for logo and colours. Nothing private is returned. |
| `bot_list_services(p_workspace)` | services | Same list the bot shows. |
| `bot_list_providers(p_workspace, p_service)` | tutors for that service | For the "choose a tutor" step. |
| `web_available_times(p_workspace, p_service, p_from, p_to, p_provider?)` | `[{start_at, end_at, provider_id, provider_name, tutors_free}]` | With `p_provider`: that tutor's times. Without ("anyone"): one row per start time, `provider_id`/`provider_name` null, `tutors_free` = how many tutors could take it. Max 62 days. Breaks after lessons are already included. |
| `web_book(p_workspace, p_service, p_start, p_provider, p_parent_name, p_phone, p_email, p_student_name, p_level?, p_mode?, p_consent)` | `[{booking_id, provider_id, provider_name, claim_code}]` or **no rows** | `p_provider` null = anyone (the free tutor with the fewest lessons that day). **No rows = that time is gone**: show "someone just took it" and reload times. `p_start` must be a returned `start_at`. `p_consent` must be true (the page shows the privacy notice with a tick box). **Adult students:** the form asks "Who is the lesson for? Me / my child"; for "me" send `p_student_name` empty and `p_parent_name` = the person's own name (the booker becomes the student); label that field "Your name" instead of "Parent name". Errors: `Consent is required`, `Parent name is required`, `Student name is required`, `A valid phone number is required`, `Email looks wrong`. |

## "Get reminders on Telegram" (claim link)

`web_book` also returns `claim_code` (20 characters, shown **once**; only its hash is stored). On the confirmation page show a button **"Get reminders on Telegram"** linking to `https://t.me/<bot_username>?start=claim_<claim_code>`. When the parent opens it, the bot hands that one booking to their chat (see `BOT_CONTRACT.md` §4a): reminders, "my lessons", cancel and move all work from then on. No login involved: only the person who just booked sees the code.

The code is a key, so the page must treat it like one:
- Build the link on the server and render it into a confirmation page that is **never cached** (`Cache-Control: no-store`) and sent with `Referrer-Policy: no-referrer`.
- Never log it, never put it in analytics events, never put it in a URL that other sites or our own access logs see (do not redirect through a URL containing it). Do not email or SMS it.
- Valid until the earlier of 24 hours or the lesson start; single use; the bot shows only the child's first name so the real parent can tell if a stranger claimed first.
- Offer it only on the page right after booking. If the parent loses it, they can still book/manage via the bot or staff.

Behaviour worth knowing:
- The parent is identified by **phone number** (Singapore: `+65 9123 4567`, `91234567` and `(65) 9123-4567` are the same person). A returning parent keeps one contact and the child is reused by name.
- A web booking never attaches to a contact that belongs to a Telegram chat, even with the same phone number. So nobody can push bookings into a bot user's account by typing their number. Staff can merge duplicates later.
- The business's admin chat and the tutor are alerted automatically (same alert inbox as the bot, `source = web`). The parent is **not** emailed or messaged yet.

Not available yet: the parent managing a booking from the web (the claim link above covers reminders and managing it in Telegram), email confirmations, deposits and payments, branding beyond what `web_get_business` returns, tutor photos, reviews.

## Independent tutor pages (same server, service role)

| Function | Returns | Notes |
|---|---|---|
| `web_get_tutor(p_slug)` | `[{workspace_id, slug, name, headline, bio, subjects[], levels[], areas[], online, in_person, rate_cents, experience_years, id_verified, listed}]` | Empty = no such tutor (404). A tutor's page is `book.kopilabs.sg/<slug>` and booking works exactly like a business (`web_get_business`, `bot_list_services`, `web_available_times`, `web_book`), because a tutor is a one-person workspace. Show an "ID verified" badge when `id_verified`; add `noindex` when `listed` is false. `rate_cents` is an indicative hourly rate (cents); real prices are on the services. |
| `web_list_tutors(p_subject?, p_level?, p_limit?)` | `[{slug, name, headline, subjects[], levels[], areas[], online, in_person, rate_cents, experience_years, id_verified}]` | Listed tutors only, newest update first, max 50. `p_subject` matches part of a subject name; `p_level` is one of `Primary, PSLE, Secondary, O-level, N-level, IP, JC / A-level, IB, Polytechnic, University, Adult learner`. |

Tutor sign-up (signed-in browser, anon key + the user's session; no server needed): sign in with Supabase Auth, call `create_workspace(name, 'solo', 'tuition')`, then `save_tutor_profile(...)` (see `docs/BACKEND.md`). To be listed the profile must be complete, and a tutor who ticks "I teach under-18s" needs the ID check (`request_id_check`, then Kopi Labs verifies). Wording for adult students: see "Adult students" above.
