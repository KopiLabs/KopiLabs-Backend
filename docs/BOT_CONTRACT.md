# Bot contract

Everything the bot may ask the backend to do, and what comes back. The bot never touches tables directly and never
writes SQL: it calls these functions over HTTP. If you need something that is not here, ask Rif to add it.
Written from the migrations in `supabase/migrations/` (up to `20261128120000`). Where this file and `BACKEND.md` differ, the migrations win.

## 1. Connecting

Every function is called as an RPC over HTTP with the **service role key** (server side only, never in a browser, never in git):

```
POST {SUPABASE_URL}/rest/v1/rpc/<function_name>
apikey: <SERVICE_ROLE_KEY>
Authorization: Bearer <SERVICE_ROLE_KEY>
Content-Type: application/json

{"p_workspace": "…uuid…", "p_chat_id": "123"}      <- JSON keys are the parameter names below
```

- Table results come back as a JSON array of rows (empty array = nothing). Scalar results come back as the bare JSON value (`null` allowed). `void` functions return nothing.
- A function that refuses raises an error: JSON `{"code", "message", "details", "hint"}`. Our own refusals come back as HTTP **400** with the `message` listed per function (stable, safe to match on). Database constraint errors (for example passing an id that does not exist, or a bad weekday in tutor hours) come back as **409** or **400** with a Postgres message; treat any non-2xx as a failure and do not show the raw text to a parent. An anon or logged-in-user key gets **401** `permission denied for function …`: these functions are for the service role only.
- Dates are `YYYY-MM-DD`, times `HH:MM`, timestamps ISO-8601 with offset (`2026-12-07T16:00:00+08:00`). All businesses default to `Asia/Singapore`; times returned are UTC instants, convert with the workspace `timezone` from `bot_get_info`.
- Pass only the parameters you need; ones marked `?` have defaults.

**Local setup** (no shared database, no shared keys): install Docker + the Supabase CLI, then from the repo root
```
supabase start         # prints API URL and keys (service_role key = SUPABASE_SERVICE_ROLE_KEY)
supabase db reset      # applies every migration, then supabase/seed.sql
bash supabase/run_tests.sh   # optional: runs all SQL tests, expects PASS for each
```
Put `SUPABASE_URL=http://127.0.0.1:54321` and the service role key in `bot/.env` (see `bot/.env.example`).
The seed gives you: business **bright-minds** (listed; tutor code `TUTOR2027`, admin code `ADMIN2027`; 3 tutors, 8 subject-style services, hours Mon–Fri 15:00–20:00 and Sat 09:00–13:00, FAQ), business **glow-salon** (unlisted), and a shared bot registered as Telegram bot id `123456789` with a fake token.

### Example (Python with `httpx`; any HTTP client works)

```python
import os, httpx
BASE = os.environ["SUPABASE_URL"] + "/rest/v1/rpc/"
H = {"apikey": os.environ["SUPABASE_SERVICE_ROLE_KEY"],
     "Authorization": "Bearer " + os.environ["SUPABASE_SERVICE_ROLE_KEY"], "Content-Type": "application/json"}

def rpc(fn, **params):
    r = httpx.post(BASE + fn, headers=H, json=params, timeout=15)
    if r.status_code >= 300:
        raise RuntimeError(f"{fn}: {r.status_code} {r.json().get('message')}")
    return r.json() if r.content else None

route = rpc("route_chat", p_type="telegram", p_external_id="123456789", p_chat_id="42", p_start_param="bright-minds")[0]
# -> {"mode": "workspace", "workspace_id": "...", "channel_id": "...", "role": "parent", "workspace_name": "Bright Minds Learning Centre"}
```
The calls in this file were checked against the real local HTTP API (arrays, scalars, 400 messages, 401 for the anon key).

## 2. The model in one minute

- **Workspace** = one business (or one solo tutor). Every call below is scoped to a workspace id.
- **Each centre has its own bot** (decision 2026-12-07); the shared Kopi Labs bot is for matching, demos and independent tutors. Both work with the same calls.
- **Contact** = a parent (kind `parent`) or a student linked to a parent. **Provider** = tutor/stylist/practitioner. **Service** = what is booked. **Booking** = service + provider + time.
- **Subjects and levels are part of the service, not separate filters.** A tuition centre defines services like "Primary Maths 60 min" or "Sec English 90 min" (the seed has generic ones), and `bot_list_providers(service)` returns the tutors who deliver that service. So the parent flow is: pick a service -> pick a tutor (or "anyone") -> pick a time. The parent's level is passed to `bot_book` as free text and saved on the student.
- **Roles in a chat**: `parent` (default), `tutor` (after the tutor code), `admin` (after the admin code). A chat can hold a different role in different businesses.
- The bot is **stateless about the business**: call `route_chat` on every incoming message; it tells you the workspace and role. Conversation steps (which question you are on) are yours to keep, in memory or your own storage.
- **Two-way safety**: every function re-checks that the contact/service/provider/booking you pass belongs to the workspace you pass. A mismatch returns `null`/`not_found` or raises `Unknown …`; it never touches another business.

## 3. Startup and every message

1. **Register the shared bot once** (service role, ops step): `register_platform_channel(p_type, p_external_id, p_token)`. For Telegram `p_external_id` is the bot id (the digits before the `:` in the token) and must match the token. Returns the channel id.
2. **For each incoming message** call `route_chat(p_type, p_external_id, p_chat_id, p_start_param?)`:
   - `p_type` = `telegram`; `p_external_id` = your bot id; `p_chat_id` = the Telegram chat id as text; `p_start_param` = the text after `/start ` in a deep link (`t.me/<bot>?start=bright-minds`), only on the first message.
   - Returns one row `{mode, workspace_id, channel_id, role, workspace_name}`:
     - `mode = "workspace"`: continue; `role` is `parent`, `tutor` or `admin`.
     - `mode = "ask"`: the chat has no business yet. Show "Which place?" with buttons/search (see below) and later call `choose_workspace`.
     - `mode = "unknown_channel"`: this bot is not registered; log and ignore.
   - On a business's own bot the workspace is fixed and `p_start_param` is ignored.
3. **Picking a business** (when `mode = "ask"`): `search_workspaces(p_query)` → `[{slug, name}]` (listed businesses only, min 2 letters, max 5). If the user types a handle instead, `choose_workspace(p_channel, p_chat_id, p_slug)` → `[{workspace_id, workspace_name}]` (empty = unknown handle). Works for unlisted businesses when the exact handle is typed.
4. **Staff recognition (decided 2026-11-29): personal invites, remembered.** There is no Telegram id on `members`. A chat becomes staff once and is then remembered, so every later `route_chat` returns `role = admin` or `tutor` for that chat and you show the staff menu straight away (nothing to resume or re-enter, even after the bot restarts). Two ways in:
   - **Personal invite (preferred, for tutors).** In the admin menu ("Invite a tutor"): list tutors with `bot_list_all_providers`, the admin picks one, you call `bot_create_staff_invite(p_channel, p_chat_id, p_workspace, 'tutor', p_provider)` (the admin chat's own channel and chat id) and get a 16-character code, shown once. Send the admin the link `https://t.me/<your_bot_username>?start=join_<CODE>` to forward to that tutor only (single use, expires in 48 hours; a new invite for the same tutor replaces the old one). When the tutor opens it, Telegram sends `/start join_<CODE>`: **do not** pass that to `route_chat`; call `route_chat` with no start param to get `channel_id`, then `bot_use_staff_invite(p_channel, p_chat_id, p_code)` -> `[{workspace_id, role, provider_id, provider_name}]` (empty = wrong, used or expired code: tell them to ask the admin for a new link; 5 wrong tries lock the chat for 15 minutes with the error `Too many attempts, try again later`; `This chat is already an admin chat` if an admin opens a tutor link). On success the chat is a tutor chat already linked to their own profile: no "pick your name" step.
   - **Shared code (fallback, and how admins get in):** `/tutor CODE` or `/admin CODE` with `unlock_role` (below). A tutor who unlocks this way still has to pick their name (`bot_list_all_providers` then `bot_link_provider`).
   - **Managing staff (admin menu):** `bot_list_staff_chats(p_workspace)` -> `[{channel_id, chat_id, role, provider_id, provider_name, last_used_at}]`; `bot_revoke_staff_chat(p_workspace, p_by_channel, p_by_chat, p_target_channel, p_target_chat)` -> `true` when that person lost access (their chat becomes a normal parent chat); errors `Only an admin chat can remove staff`, `You cannot remove yourself`. When the owner rotates the codes (web app), **all** staff chats go back to `parent` and unused invites are cancelled.
   **Unlocking with a shared code**: `/tutor CODE` or `/admin CODE` → `unlock_role(p_channel, p_chat_id, p_code)` → `[{workspace_id, role}]` (empty = wrong code). 5 wrong codes in 15 minutes locks that chat (error `Too many attempts, try again later`). The chat now routes to that business with that role. A chat's role only goes up (admin > tutor > parent): unlocking with a lower role never demotes it; only `bot_revoke_staff_chat` or the owner rotating the codes does.

## 4a. Claim a web booking (`/start claim_<CODE>`)

After booking on the website, the parent taps "Get reminders on Telegram" and Telegram sends `/start claim_<CODE>`. **Do not pass that to `route_chat`.** Call `route_chat` with no start param to get `channel_id`, then `bot_claim_booking(p_channel, p_chat_id, p_code)` -> `[{workspace_id, workspace_name, booking_id, contact_id, student_first_name, service_name, provider_name, start_at}]`.
- Success: say what was linked using **only** the first name, e.g. "Done! I've linked Ethan's Maths lesson with Ms Tan on Sat 7 Dec, 3pm. I'll remind you before it." The chat is now routed to that business and the booking appears in `bot_my_bookings` for `contact_id`. Then show the normal parent menu (and the privacy notice + `bot_record_consent` if this is their first time in this business).
- Empty result = wrong, already used, expired, cancelled or from another business: "This link doesn't work any more. Please book again or message the centre." Do not say which.
- Errors: `Too many attempts, try again later` (5 wrong tries lock the chat for 15 minutes), `Unknown channel`.
- Only that one booking moves; the person's other web bookings, phone and email are not copied. On a business's own bot, only that business's bookings can be claimed.

## 4. Parent functions

All take `p_workspace` (from `route_chat`). `contact` = the parent contact id from `bot_get_or_create_contact`.

| Function | Returns | Notes |
|---|---|---|
| `bot_get_or_create_contact(p_workspace, p_channel, p_chat_id, p_name?, p_phone?)` | contact id | `p_channel` = `telegram`. Call on first contact; pass the Telegram first name. Fills a placeholder name and empty phone once, never overwrites. Error `Unknown workspace`. |
| `bot_find_contact(p_workspace, p_channel, p_chat_id)` | `[{id, name, consent_at, consent_version, has_phone}]` or empty | Read only: creates nothing. Use it **before "I agree"** to check consent (ask again when `consent_version` differs from `privacy_notice_version`), and call `bot_get_or_create_contact` only after the parent agrees, so a chat that never agrees leaves no contact. Empty = no contact for this chat in this business yet. `has_phone` = a phone is saved (yes/no, the number is never returned): skip the phone question when true. |
| `bot_record_consent(p_workspace, p_contact, p_version?, p_channel?, p_text_hash?)` | void | Call after the parent taps "I agree" on the privacy notice (PDPA). `consent_at` keeps the first time; one record is kept per distinct notice (version, channel, hash). **`bot_book` refuses a contact that has not agreed** (`Consent is required`). |
| `bot_get_consent(p_workspace, p_contact)` | `[{consent_at, version, channel, text_hash, agreed_at}]` or empty | Latest record. Ask again when `version` differs from `privacy_notice_version`. |
| `bot_get_info(p_workspace)` | `[{name, address, phone, hours, timezone, labels, settings, pdpa_contact_name, pdpa_contact_email, privacy_notice_version}]` | `labels` = how this business names things (Tutor/Stylist, Student/Client, Lesson/Appointment). Use them in messages. `settings.cancel_cutoff_hours`, `settings.levels`, `settings.trial_times` are useful. `settings.bot_books_regular_lessons` (boolean, **off unless `true`**): off = the bot books trials only and offers "Ask staff about lessons" when a trial is used; on = it may also book the business's regular (non-trial) services. |
| `bot_get_faq(p_workspace)` | `[{id, title, keywords, answer}]` | In display order. Match user text against `keywords`; otherwise show titles as buttons. |
| `bot_list_services(p_workspace)` | `[{id, name, duration_min, price_cents, mode, capacity, is_trial, eligible_field, eligible_values}]` | Active services. `is_trial` = a trial lesson (one per child). `eligible_field` is `level` when only the listed `eligible_values` may book (null = anyone; an empty level is never refused). `capacity > 1` = group class. `mode` = `in_person`, `online` or `both`. |
| `bot_list_providers(p_workspace, p_service)` | `[{id, name}]` | Tutors who offer that service. |
| `bot_available_times(p_workspace, p_service, p_from, p_to, p_provider?)` | `[{provider_id, provider_name, start_at, end_at}]` | Free start times, soonest first, max 62 days. They already include the break after lessons (the service's buffer or the business default `settings.buffer_between_bookings_min`, whichever is larger; the seed business uses 10 minutes, so times step 15:00, 16:10, ...), so show exactly what is returned and do not add your own gap. Past times and taken times are excluded. Without `p_provider` you get every tutor's times ("anyone"). |
| `bot_book(p_workspace, p_contact, p_service, p_provider, p_start, p_student_name, p_level?, p_mode?)` | booking id, or `null` | `null` = the time is no longer free (someone else got it): tell the parent and re-query times. `p_start` must be one of the `start_at` values returned. Creates the student record once per parent+name. `p_mode` = `centre` or `online`. **Booking for yourself (adult student):** send `p_student_name` as `''`; the lesson is booked under the contact's own name, so pass the person's Telegram name to `bot_get_or_create_contact` first, and ask "Who is the lesson for? Me / my child" (child -> ask the name). Errors: `Unknown contact`, `Consent is required`, `Not eligible for this level`, `Trial already used`, `Your name is required` (self booking but the contact's name is still the placeholder), `Student name is required` (over 80 chars). |
| `bot_list_students(p_workspace, p_contact)` | `[{id, name, level, level_set_at}]` | The parent's children (student records under this parent), by name. Read only. `level_set_at` = when the level was last set or confirmed (the latest of the record's creation, a change of `level` in `audit_log`, and `custom.level_set_at`); the bot asks "still right?" when it is before 1 January of this year. Use it for child buttons ("Ben (P5)") before asking for a name; send the chosen `name` and `level` to `bot_book`, which reuses the record by name. Empty for a new parent (ask the name and level). Every record is listed whatever its status. |
| `bot_my_bookings(p_workspace, p_contact)` | `[{booking_id, service_name, provider_name, student_name, start_at, end_at, mode, service_id, provider_id, student_contact_id}]` | Upcoming confirmed lessons, soonest first. |
| `bot_cancel(p_workspace, p_contact, p_booking)` | text | `cancelled`, `too_late`, `not_found`, `legacy`. `too_late` = inside the business's cut-off (default 24h): tell the parent to message staff (offer `bot_send_staff_message`). `not_found` also covers someone else's booking. |
| `bot_reschedule(p_workspace, p_contact, p_booking, p_new_start)` | text | `rescheduled`, `too_late`, `unavailable` (new time not free; booking unchanged), `not_found`, `legacy`. |
| `bot_set_student_level(p_workspace, p_contact, p_student, p_level)` | text | `saved` or `not_found` (not this parent's child in this business). The parent changed the level (Change level) or confirmed it ("Ben, P5: still right?" -> Yes). Saves `level` and `custom.level_set_at`. Errors: `Level is required` (empty or over 40 characters), `Consent is required`. Send one of the business's own level values. |
| `bot_create_lead(p_workspace, p_contact, p_parent_name, p_student_name, p_phone, p_level?, p_subject?, p_preferred_time?)` | lead id | Free-trial sign-up. Errors: `Parent name and phone are required`, `Unknown contact`. |
| `bot_send_staff_message(p_workspace, p_contact, p_body)` | message id | "Talk to staff". Trims; 1–2000 chars else `Message must be 1 to 2000 characters`. Admin chats are alerted automatically (see §6). |

## 5. Tutor functions (chat role `tutor`)

First time after `unlock_role`: show `bot_list_all_providers(p_workspace)` → `[{id, name}]`, let them pick their name, then `bot_link_provider(p_channel, p_chat_id, p_workspace, p_provider)` → `true`/`false`. On later messages `bot_my_provider(p_channel, p_chat_id, p_workspace)` → `[{provider_id, provider_name}]` tells you who they are (empty = not linked yet). Use that provider id below. (Identity is "trust the person who has the tutor code"; acceptable inside one business.)

| Function | Returns | Notes |
|---|---|---|
| `bot_tutor_week(p_workspace, p_provider, p_from?, p_days?)` | `[{booking_id, student_name, parent_name, service_name, start_at, end_at, mode}]` | Their lessons from `p_from` (default today) for `p_days` (default 7, max 31). |
| `bot_tutor_hours(p_workspace, p_provider)` | `[{kind, weekday, day, start_time, end_time}]` | `kind` = `weekly` (has `weekday`, 0 = Sunday), `off` or `extra` (have `day`; `off` with no times = whole day). |
| `bot_tutor_set_weekly_hours(p_workspace, p_provider, p_rules)` | count | `p_rules` = `[{"weekday":1,"start":"15:00","end":"20:00"}, …]`, replaces ALL weekly hours, max 28 entries. A bad entry raises (a Postgres check error) and leaves the old hours untouched. |
| `bot_tutor_add_off(p_workspace, p_provider, p_day, p_start?, p_end?)` | void | Leave. No times = whole day; give both times for part of a day. Error `Give both start and end, or neither for the whole day`. |
| `bot_tutor_add_extra(p_workspace, p_provider, p_day, p_start, p_end, p_weeks?)` | count | Extra hours on a date, repeated weekly for `p_weeks` (1–8, default 1). Errors: `Weeks must be 1 to 8`, `End must be after start`. |
| `bot_tutor_remove_exceptions(p_workspace, p_provider, p_day)` | count removed | Undo leave/extra for a day. |
| `bot_tutor_cancel(p_workspace, p_provider, p_booking)` | text | `cancelled`, `not_found` (also: not their lesson), `legacy`. No cut-off for tutors. The parent and admin are alerted automatically. |

## 6. Admin functions and the alert inbox (chat role `admin`)

Bookings are made from several places (this bot, the web booking page, the CRM), so **never rely on your own code path to know something happened**. Instead poll the outbox:

- `bot_pending_notifications(p_limit?)` → rows `{notification_id, workspace_id, audience, kind, payload, channel_id, channel_type, chat_id, created_at}`. One row **per target chat**: send `payload` (formatted as a message) to `chat_id` on that channel. Poll every ~3–5 seconds.
- After sending to all rows that share a `notification_id`, call `bot_mark_delivered(p_ids)` (`p_ids` = array of notification ids) → number marked. Unmarked rows come back on the next poll (retry); alerts older than 24h are dropped.
- `audience`: `admin` (admin chats), `provider` (that tutor's chat), `parent` (that parent's chat). Who hears what: a booking/cancel/reschedule alerts the admin always, the tutor unless the tutor did it, the parent unless the parent did it (`payload.actor` = `parent`, `staff` or `provider`).

| `kind` | `payload` fields |
|---|---|
| `booking_created`, `booking_cancelled`, `booking_rescheduled` | `booking_id, service, provider_id, provider, student, parent_name, parent_phone, start_at, end_at, mode, actor`; rescheduled also `old_start` |
| `lead_created` | `lead_id, parent_name, student_name, phone, level, subject, preferred_time, source` |
| `message_from_parent` | `message_id, contact_id, parent_name, phone, body` |

Replying to a parent: when the admin answers a `message_from_parent`, call `bot_reply_to_contact(p_workspace, p_contact, p_body, p_admin_chat?)` (`p_contact` = `payload.contact_id`). It logs the reply and returns `[{channel_id, channel_type, chat_id}]`: send the text to those chats. Errors: `Unknown contact`, `Message must be 1 to 2000 characters`.

`bot_notify_targets(p_workspace)` → `[{channel_id, channel_type, chat_id, role}]` lists the admin chats if you need them directly.

`bot_booking_source(p_workspace, p_booking)` → `bot`, `web` or `crm` (where the booking was made), or null if it isn't that business's booking. The booking payload has no source: use this to say in a `booking_created` alert whether a parent booked through the bot or the booking page. Read only.

### Talk to staff: who the parent is talking to
| Function | Returns | Notes |
|---|---|---|
| `bot_open_thread(p_workspace, p_contact, p_reason?)` | boolean | `true` = this call handed the parent to staff; `false` = already with staff. Opening again after a close starts with empty `bot_data`. |
| `bot_close_thread(p_workspace, p_contact, p_staff_chat?)` | boolean | Omit `p_staff_chat` when the parent ends it ("I don't need help"). With it, the chat must be an admin of **that** business (`Not allowed`). `true` = this call closed it. |
| `bot_get_thread(p_workspace, p_contact)` | `[{status, reason, handed_off_at, assigned_to, closed_at, closed_by, bot_data}]` or empty | `status` `bot`/`staff`. `closed_by` is `parent` or `staff:<chat id>`. Use it after a restart. |
| `bot_set_thread_data(p_workspace, p_contact, p_data)` | boolean | Your own JSON object (max 4000 bytes), saved whole. **Ids and times only: no message text, names or phones.** `false` = no thread yet. |
| `bot_log_thread_event(p_workspace, p_contact, p_event, p_reason?, p_staff_chat?)` | uuid | One row of history in `thread_events` per event (`staff_threads` keeps only the latest). `p_event`: `handed_off`, `no_staff` (no admin chat, so not handed off), `send_failed` / `stuck` (closed again: nobody was alerted), `resumed` (with `p_staff_chat`), `parent_ended`. `p_reason`: your code for why (max 50 characters). Errors: `Unknown contact`, `Unknown event`, `Reason too long`, `Staff chat only for resumed`. Codes and ids only. |

**Replying:** `bot_reply_to_contact` now requires `p_admin_chat` to be an admin chat of that business, else `Not allowed`. Staff actions on an alert are checked against the alert's own business, not the chat's current one.

**One-time links:** `bot_claim_booking` and `bot_use_staff_invite` can now raise `This link was already used` when two taps arrive together: treat it like an expired link.

**Minimum notice:** a business can set `settings.min_notice_minutes` (default 0). Free times and booking respect it for parents; nothing for the bot to calculate.

## 7. Timers (the bot runs these; the database sends nothing)

**Reminders**, about once a minute: `bot_due_reminders(p_now?)` → rows `{booking_id, workspace_id, hours, audience, channel_id, channel_type, chat_id, service_name, provider_name, student_name, start_at, mode}` (`audience` = `parent` or `provider`, one row per target chat; `hours` = which reminder, e.g. 24 or 2). Send each, then call `bot_mark_reminded(p_booking, p_hours)` once per booking after all its rows are sent. If you skip the mark it will be returned again. A lesson booked less than 24h ahead gets no 24h reminder; a missed larger reminder is never sent after a smaller one.

**Morning schedule**, every few minutes: `bot_due_daily_summaries(p_now?)` → rows `{workspace_id, day, audience, provider_id, channel_id, channel_type, chat_id, lessons, new_leads}`. `audience = admin`: all lessons that day (`lessons` is a JSON array of `{start_at, end_at, service, provider, student, parent, mode}`, possibly empty) plus `new_leads`; `audience = provider`: only that tutor's lessons, only if they have some. Due once the business's local time passes `settings.daily_summary_time` (default 08:00). After sending the whole workspace's rows call `bot_mark_summary_sent(p_workspace, p_day)`.

### Hosted bot (webhooks on Vercel; bot_hosting migration)

When the bot runs as short web requests instead of one long process, use these instead of polling, so two requests at once never send the same thing twice:

- **Alerts:** `bot_claim_notifications(p_limit?, p_lease_seconds?)` → the same rows as `bot_pending_notifications`, each leased to you (default 120 s). Send, then `bot_mark_delivered`; if you die, the lease runs out and the next call takes it. A new alert POSTs `/api/alerts` to the bot (below).
- **Reminders, per recipient:** `bot_due_reminder_targets(p_now?)` → the `bot_due_reminders` rows not yet claimed. Before sending one: `bot_claim_reminder(p_booking, p_hours, p_channel, p_chat_id)` → `true` = yours. If the send clearly never reached Telegram: `bot_release_reminder(same)`. Don't call `bot_mark_reminded`: a booking is marked once all its recipients are claimed.
- **The bot's notes per chat:** `bot_session_get(p_workspace, p_key)` → `{state_data, version, expires_at}` or nothing; `bot_session_put(p_workspace, p_key, p_channel, p_chat_id, p_state, p_expires_at, p_version?)` → new version, or `null` if someone else saved first (`p_version` null = new notes); `bot_session_delete(p_workspace, p_key, p_version?)`. Expiry within a day, 16 kB max (hints `bad_expiry`, `too_large`).
- **Telegram updates:** `bot_seen_update(p_workspace, p_bot, p_update_id, p_hold_seconds?)` → `true` = handle it (held for you, default 120 s); `false` = another request has it, or it's done. After handling: `bot_update_done(p_workspace, p_bot, p_update_id)`. A resend after the hold ran out is yours again. Keep the host's time limit under the hold.
- **Wake-ups:** the database POSTs `{}` with header `X-Kopi-Secret` to Vault `kopi_bot_base_url` + `/api/alerts` (new alert), `/api/tick` (every minute) and `/api/health` (every 5 minutes). Nothing is sent while the Vault secrets `kopi_bot_base_url` and `kopi_bot_secret` are missing.

## 8. Channels and tokens

- The shared bot's token lives in your `.env` (you need it to talk to Telegram) **and** is registered with `register_platform_channel` so `route_chat` can recognise the bot id. `.env` is never committed.
- A business's own bot: connect it once with `set_channel(p_workspace, 'telegram', p_external_id, p_token)` using the service role (an owner screen comes later); the bot server gets its token with `get_channel_token(p_channel)` (text, or `null` if disabled) and its webhook secret from `resolve_channel(p_type, p_external_id)` → `[{channel_id, workspace_id, webhook_secret}]`. Use the webhook secret as Telegram's `secret_token` and reject updates without it.
- Do not log tokens, service keys, unlock codes, or message bodies at info level.
- `bot_sessions` is the bot's own (service role only, bot_sessions_service_only): members and tutors can't read it, so a parent's unfinished booking stays with the bot.

## Refusal codes (GitHub #58)
Refusals carry a stable code in `hint` (PostgREST returns it next to `message`). Read `hint` first, fall back to the message.
`consent_required`, `not_eligible`, `trial_used`, `unknown_contact`, `name_required`, `too_many_attempts`, `already_admin`,
`link_used`, `not_admin_chat`, `unknown_provider`, `too_many_invites`, `cannot_remove_self`, `not_allowed`.
`name_required` also covers a name that is too long. Result words (`not_found`, `too_late`, ...) are unchanged.

## 9. Things the bot must handle

- **`null` / `unavailable` on booking**: the time was taken. Re-fetch times and show new ones.
- **Idempotency**: Telegram can deliver an update twice. `bot_book` is not idempotent by itself (a second call for the same time returns `null`), so de-duplicate updates by `update_id` in the bot.
- **Never put the service role key in any browser code.** Never call a function for a workspace other than the one `route_chat` returned for that chat.
- **Spam / rate limiting** is not enforced in the database (except code attempts). Add basic limits in the bot (messages per minute per chat).
- **Privacy**: show the privacy notice on the first message and call `bot_record_consent` when accepted; do not discuss health details (clinic template rule).
- **Not available to the bot (yet)**: payments, packages, inbox assignment, automations beyond the above, AI answers, WhatsApp/Instagram specifics, matching ("find me a tutor", planned for January).

## 10. Do not use

`book_slot`, `cancel_booking`, the old `slots` table, and anything starting with `_` are legacy or internal.
