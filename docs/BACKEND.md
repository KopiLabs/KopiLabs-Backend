# Kopi Labs backend inventory

Living list. Update it in the same commit as any migration. "UI" says whether the web app uses it yet:
`—` not started · `todo` needed for the pilot · `later` after the pilot slice.

Dev DB: Supabase `ugmcgjxvzhrlzyygkgfn` (Seoul, **dev only, no real client data**). Prod (Singapore) not created yet.

## Migrations (in `supabase/migrations/`)

| Version | Name | Applied to dev | In repo |
|---|---|---|---|
| 20261123082606 | kopi_hub_schema | yes | yes |
| 20261123082633 | kopi_hub_demo_data | yes | **no** (function dropped later; guarded with `if exists`) |
| 20261123082657 | kopi_hub_grants | yes | yes |
| 20261125120000 | workspaces_and_services | yes | yes |
| 20261125130000 | scope_provider_access | yes | yes |
| 20261126090000 | bookable_times | yes | yes |
| 20261126100000 | book_service | yes | yes |
| 20261126110000 | cancel_reschedule | yes | yes |
| 20261127090000 | workspace_templates | yes | yes |
| 20261127100000 | late_cancelled_status | yes | yes |
| 20261127110000 | admin_can_add_members | yes | yes |
| 20261127120000 | hardening | yes | yes |
| 20261127130000 | channels | yes | yes |
| 20261128090000 | main_bot_routing | yes | yes |
| 20261128100000 | bot_parent_functions | yes | yes |
| 20261128110000 | bot_staff_side | yes | yes |
| 20261128120000 | bot_reminders_summaries | yes | yes |
| 20261128130000 | fix_set_channel_platform | yes | yes |
| 20261129090000 | buffer_after_bookings | yes | yes |
| 20261129100000 | rotate_codes_revokes_staff_chats | yes | yes |
| 20261129110000 | staff_invites | yes | yes |
| 20261129120000 | link_chat_never_downgrades | yes | yes |
| 20261130090000 | web_booking | yes | yes |
| 20261130100000 | booking_claims | yes | yes |
| 20261202100000 | self_booking | yes | yes |
| 20261203100000 | tutor_profiles | yes | yes |
| 20261207100000 | pilot_requests | yes | yes |
| 20261207110000 | connect_centre_bot | yes | yes |
| 20261207120000 | audit_limits_reserved | yes | yes |
| 20261210160000 | bot_list_students | yes | yes |
| 20261211100000 | bot_find_contact | yes | yes |
| 20261213120000 | bot_set_student_level | yes | yes |
| 20261215100000 | bot_thread_events | yes | yes |
| 20261216100000 | staff_read_waiting_threads (owners and admins can READ their own business's talk-to-staff threads, for the dashboard; read only) | yes | yes |
| 20261216110000 | more_business_types (templates design and general, labels group/guardian; create_workspace accepts them) | yes | yes |
| 20261216120000 | staff_book (staff add a booking from the dashboard: finds or creates the client by phone, books via book_service as source crm; book_service now also lets a provider book their OWN calendar) | yes | yes |
| 20261216130000 | providers_staff_write (only owners and admins can add, change or remove providers; every member can still read them) | yes | yes |
| 20261217110000 | error_codes (every refusal the bot or website recognises now also carries a stable code in HINT; messages unchanged; 26 functions re-created, GitHub #58) | no | no |
| 20261217100000 | bot_booking_source (where one business's booking was made: bot, web or crm; read only, for the bot's staff alerts) | no | yes |
| 20261218100000 | bot_hosting (the bot on Vercel webhooks: alerts leased to one caller, reminders claimed per recipient, the bot's notes per chat with a version and expiry, Telegram updates held while handled, wake-ups by pg_net and Supabase Cron; add-only) | no | yes |
| 20261218110000 | bot_sessions_service_only (only the bot reads or writes `bot_sessions`; members, tutors included, lose read access; not add-only) | no | yes |
| 20261218120000 | front_desk_role (members.role gains `front_desk`: sees and edits every customer, any booking, notes, messages and waiting threads, no deletes, no settings or team; staff (provider) may edit the customers they serve; only owner/admin may change a customer's chat link; `add_member` accepts front_desk; not add-only: role check, new policies and trigger on `contacts`; the bot is unaffected, its roles are in `chat_links`) | no | no |
| 20261218130000 | customer_record (`contacts.source`, `assigned_to` (account owner, must be on the team), `marketing_ok` + `marketing_ok_at`; tables `follow_ups` and `contact_files`; private storage bucket `contact-files` (PDF/PNG/JPG, 10 MB, owner/admin/front desk only); `team_names()` and `can_serve_path()`; the contacts guard trigger now also stops staff changing the account owner or marketing consent; add-only for the bot, no `bot_*` function touched; known gap: deleting a customer leaves the stored files, remove them in the PDPA deletion routine) | no | no |
| 20261218140000 | team_access (table `team_invites`: one email, one role, one use, 7 days, only a hash of the link secret stored; functions `create_team_invite`, `team_invite_preview` (anon-callable, shows business + role + masked email), `accept_team_invite` (login email must match), `revoke_team_invite`, `set_member_role`, `remove_member`. The owner can't be changed or removed, admins are the owner's to manage, nobody changes their own role; removing someone unlinks their tutor profile and clears account-owner and open follow-up assignments. Add-only; `add_member` unchanged) |
| 20261218150000 | closed_days (table `closed_days`; `close_day(p_workspace, p_day, p_reason)` writes a full-day `off` row in `availability_exceptions` for every active tutor, tagged by the new nullable column `closed_day_id`, so the booking engine and bot honour it with no change to any booking function; returns how many bookings are already that day; `reopen_day` deletes it and the tagged rows cascade. Owner/admin only, team reads. Known gaps: a tutor added later isn't shut on already-closed days; existing bookings are left for staff to move) |
| 20261219120000 | customer_fields (builds on the unused `custom_fields` table: new `hidden` and `staff_can_see`, 30 visible boxes max, no duplicate names; its all-member policy replaced with team read / owner+admin write. New table `contact_field_values`, type-checked, visible only if you can see both the customer and the box. `contacts.custom` and everything the bot uses are untouched) |

## Tables

| Table | Holds | Who can touch it (RLS) | UI |
|---|---|---|---|
| workspaces | business or solo provider: type, template, plan, labels, branding, settings, `slug` (public handle, unique, auto-made from the name), `listed` (opt-in to bot search), tutor/admin unlock codes (unique, hidden from browser roles) | members read safe columns; owner updates safe columns only (not plan/type/template/codes). **Frontend must select explicit columns, not `*`** | todo |
| members | login ↔ workspace with role owner/admin/front_desk/provider | members read; owner deletes others | todo |
| providers | tutors/stylists; optional `user_id` login link | members | todo |
| services | what is sold: length, price, buffer, capacity, mode | members read; owner/admin write | todo |
| provider_services | who delivers which service | members read; owner/admin write | todo |
| availability_rules | weekly hours per provider | members read; owner/admin or that provider write | todo |
| availability_exceptions | leave (`off`) and extra hours | same as rules | todo |
| contacts | parents/students; `consent_at` = PDPA consent time (set by the bot after the privacy notice) | owner/admin all; front_desk read, add, edit (no delete); provider reads and edits only customers they have bookings with (never the chat link) | todo |
| messages | "Talk to staff" log, both directions (`in` from parent, `out` admin reply) | owner/admin read and write; service role all | later (Inbox) |
| notifications | alert outbox: booking created/cancelled/rescheduled, lead, parent message; one row per audience (admin/provider/parent); written by triggers, read by the bot | service role only | n/a (bot) |
| summary_log | which workspace/day had its morning schedule sent | service role only | n/a (bot) |
| staff_invites | single-use staff invites (hash of the code, role, the tutor it is for, expiry, who used it) | service role only | n/a (bot) |
| chat_links | which business each chat on the shared bot is talking to, as parent/tutor/admin; one current business per chat | service role only | n/a (bot) |
| code_attempts | failed unlock attempts (5 per chat per 15 min) | service role only | n/a (bot) |
| channels | a workspace's Telegram/WhatsApp/Instagram connection (`workspace_id` null = the shared Kopi Labs bot): type, external id (bot id / phone_number_id / page id), status. Token lives in Vault; webhook secret and secret ref are hidden from browser roles (column grants) | owner/admin read the safe columns; writes only via functions; service role all | todo (Settings → Channels) |
| tutor_profiles | independent tutor's public profile: headline, bio, subjects, levels (Primary to Adult learner), areas, online/in-person, indicative hourly rate, experience, `teaches_minors`, `id_check_status` (none/pending/verified/rejected). Solo workspaces only | members read; writes only via `save_tutor_profile` / `request_id_check`; ID result set by platform owner only | todo |
| consent_records | which privacy notice a contact agreed to (version, channel, text hash, time) | service role only | n/a |
| staff_threads | "talk to staff" state per parent (bot/staff, who closed it) plus the bot's own ids/times | service role only | later (Inbox) |
| thread_events | "talk to staff" history: one row per event (handed off, not handed off: no staff / alerts failed / stuck, resumed by which admin chat, ended by the parent), reason code and time; ids and codes only; goes with the parent (cascade) | service role only | later (Inbox) |
| audit_log | who changed which record and which fields (never the values); written only by triggers; no retention limit yet | owner/admin read their business; nobody writes | todo |
| rate_hits | website rate limit counters (scrambled keys, kept 1 day) | service role only | n/a |
| leads | pipeline | owner/admin only | later |
| bookings | lessons: service + provider + time | owner/admin all; provider reads/updates own | todo |
| slots | old hand-posted slots (bot only, going away in week 3) | members | — |
| subjects, faq, custom_fields | tuition setup | members | later |
| activity | notes/timeline | owner/admin all; provider reads/adds on visible contacts | later |
| bot_sessions | the bot's notes per chat, with `version`, `updated_at`, `expires_at` (bot_hosting); a parent's unfinished booking: child's name, level, school | service role only (bot_sessions_service_only; was read: members) | — |
| bot_kv | bot state | read: members; write: service role | — |
| reminder_claims | which recipient's reminder a bot request has taken (booking, hours, channel, chat) | service role only | n/a |
| bot_updates | Telegram updates being handled or done (business, bot, update id, hold time) | service role only | n/a |

Not built yet: packages, invoices, payments, conversations, messages, tasks, automations, audit_log,
match_requests, match_offers, fees, subscriptions, reviews, reports.

## Functions

| Function | What it does | Callable by | Tested | UI |
|---|---|---|---|---|
| is_member / is_owner / is_staff / is_own_provider | access helpers used by RLS | authenticated, service | via RLS tests | n/a |
| create_workspace(name, type, template) | new workspace + owner; template (tuition/salon/clinic) sets labels + starter services (4/3/3); solo also gets a provider offering them all; rejects unknown type/template | authenticated | yes | todo |
| add_member(workspace, email, role) | add an existing login; owner/admin add providers, only owner adds admins; solo workspaces refuse | owner, admin | yes | todo |
| workspace_team(workspace) | list team with emails | owner/admin | yes | todo |
| bookable_times(service, from, to, provider?) | free start times from hours, leave, bookings, buffer, capacity | members, service role | yes | todo |
| book_service(service, provider, start, student…) | books a free time, returns id or null; locks per provider | owner/admin, service role | yes (sequential) | todo |
| set_channel(workspace, type, external_id, token) | owner connects a channel; stores token in Vault; reconnect updates in place; refuses a channel already used by another workspace; Telegram bot id must match the token | owner | yes | todo |
| remove_channel(channel) | owner disconnects; deletes the row and the Vault secret | owner | yes | todo |
| resolve_channel(type, external_id) | **bot**: incoming chat → channel id, workspace id, webhook secret (active channels only) | service role only | yes | n/a (bot) |
| get_channel_token(channel) | **bot**: decrypted token (active channels only) | service role only | yes | n/a (bot) |
| workspace_codes(workspace) | tutor code for owner/admin; admin code for owner only | owner, admin | yes | todo (Settings → Team) |
| rotate_workspace_codes(workspace) | owner replaces both codes with fresh random ones | owner | yes | todo |
| register_platform_channel(type, external_id, token) | registers the shared Kopi Labs bot (no workspace); token in Vault | service role only | yes | n/a (ops) |
| route_chat(type, external_id, chat_id, start_param?) | **bot, every new message**: which business is this chat for? returns `workspace` (id, name, role), `ask`, or `unknown_channel`. Order: business's own bot > deep link slug > remembered > ask | service role only | yes | n/a (bot) |
| search_workspaces(query) | listed businesses by name/slug (min 2 letters, max 5) | service role only | yes | n/a (bot) |
| choose_workspace(channel, chat_id, slug) | chat picks a business on the shared bot (works for unlisted slugs); refused on a business's own bot | service role only | yes | n/a (bot) |
| unlock_role(channel, chat_id, code) | tutor/admin code → links the chat as tutor/admin; never downgrades; 5 wrong tries lock the chat for 15 min | service role only | yes | n/a (bot) |
| **Parent bot functions** (all service role only; every one takes the workspace id from `route_chat` and re-checks that contact/service/provider/booking belong to it) | | | | |
| bot_get_or_create_contact(workspace, channel, chat_id, name?, phone?) | parent contact for a chat; same chat = same contact; fills placeholder name/empty phone only; separate per business | service role | yes | n/a (bot) |
| bot_find_contact(workspace, channel, chat_id) | the parent contact for a chat (id, name, consent_at, consent_version, has_phone yes/no, never the number), or no row; read only, creates nothing; separate per business | service role | yes | n/a (bot) |
| bot_record_consent(workspace, contact) | records PDPA consent once (keeps first timestamp) | service role | yes | n/a (bot) |
| bot_list_services(workspace) / bot_list_providers(workspace, service) | active services; providers offering one | service role | yes | n/a (bot) |
| bot_available_times(workspace, service, from, to, provider?) | free times with provider names, from `bookable_times` | service role | yes | n/a (bot) |
| bot_book(workspace, contact, service, provider, start, student_name, level?, mode?) | creates/reuses the student contact linked to the parent, books via `book_service` (source 'bot'); returns id or null if the time went | service role | yes | n/a (bot) |
| bot_my_bookings(workspace, contact) | parent's upcoming confirmed bookings | service role | yes | n/a (bot) |
| bot_list_students(workspace, contact) | a parent's children (id, name, level, level_set_at), by name; read only; level_set_at = latest of created_at, an audited level change, custom.level_set_at; empty for another business's or unknown contact | service role | yes | n/a (bot) |
| bot_cancel(workspace, contact, booking) / bot_reschedule(workspace, contact, booking, new_start) | own bookings only; 24h cut-off applies; results cancelled/rescheduled/too_late/unavailable/not_found/legacy | service role | yes | n/a (bot) |
| bot_set_student_level(workspace, contact, student, level) | a parent changes or confirms their own child's level: writes contacts.level and custom.level_set_at; `saved` / `not_found`; refuses an empty level and no consent | service role | yes | n/a (bot) |
| bot_create_lead(workspace, contact, parent_name, student_name, phone, level?, subject?, preferred_time?) | free-trial sign-up becomes a lead (source bot, stage new) | service role | yes | n/a (bot) |
| bot_notify_targets(workspace) | admin chats to alert about bookings, cancellations, leads, messages | service role | yes | n/a (bot) |
| **Staff-side bot functions**: full argument/return/error details in `BOT_CONTRACT.md` §4-§7 | | | | |
| bot_get_info, bot_get_faq | business details and FAQ for "ask a question" | service role | yes | n/a (bot) |
| bot_send_staff_message, bot_reply_to_contact | parent → staff message (alerts admins); admin reply returns where to send it | service role | yes | n/a (bot) |
| bot_pending_notifications, bot_mark_delivered | the alert inbox: poll, send to each target chat, mark delivered | service role | yes | n/a (bot) |
| bot_list_all_providers, bot_link_provider, bot_my_provider | tutor picks their name after the tutor code; chat linked to that provider | service role | yes | n/a (bot) |
| bot_tutor_week, bot_tutor_hours, bot_tutor_set_weekly_hours, bot_tutor_add_off, bot_tutor_add_extra, bot_tutor_remove_exceptions | tutor sees their week; sets weekly hours (replace all), leave, extra hours (1-8 weeks) | service role | yes | n/a (bot) |
| bot_tutor_cancel | tutor cancels own lesson (no cut-off); parent + admin alerted | service role | yes | n/a (bot) |
| bot_due_reminders, bot_mark_reminded | 24h/2h reminders to parent and tutor; no instant reminder for late bookings; one at a time | service role | yes | n/a (bot) |
| bot_due_daily_summaries, bot_mark_summary_sent | morning schedule: admin always, tutors with lessons; once per workspace per local day | service role | yes | n/a (bot) |
| cancel_service_booking / reschedule_booking now take a 3rd/4th arg `p_actor` (parent/staff/provider) and record `bookings.changed_by`, which decides who is alerted | | | | |
| bot_create_staff_invite, bot_use_staff_invite | admin chat invites one tutor (code returned once); the tutor's link redeems it (single use, 48h, 5-try lockout, never downgrades an admin chat) | service role | yes | n/a (bot) |
| bot_list_staff_chats, bot_revoke_staff_chat | list staff chats; an admin removes one person (not themselves) | service role | yes | n/a (bot) |
| **Web booking page functions** (service role, called by the page's server): full details in `WEB_CONTRACT.md` | | | | |
| web_get_business(slug) | public details of a business by its handle (no codes, nothing private) | service role | yes | todo (booking page) |
| web_available_times(workspace, service, from, to, provider?) | free times; "anyone" = one row per start with tutors_free | service role | yes | todo |
| web_book(…, consent) | books from the page; phone-matched web contact, consent required, anyone picks the least busy tutor, never attaches to a bot user's contact; no rows if the time is gone | service role | yes | todo |
| bot_claim_booking(channel, chat_id, code) | one-time claim of a web booking into a Telegram chat (single use, hashed, <= 24h, moves one booking only, 5-try lockout, business bots refused for other businesses) | service role | yes | n/a (bot) |
| save_tutor_profile(workspace, headline, bio, subjects, levels, areas, online, in_person, rate_cents, experience_years, teaches_minors) | the solo tutor saves their profile (text trimmed, subjects de-duplicated, levels from a fixed list); unlists them if the change makes them ineligible | signed-in owner of a solo workspace | yes | todo |
| request_id_check(workspace) | tutor asks for the ID check (none/rejected -> pending) | signed-in owner | yes | todo |
| admin_set_id_check(provider, status) | platform owner records the check result; anything but `verified` unlists a tutor who teaches minors | service role only | yes | n/a (Rif) |
| tutor_can_list(workspace) + trigger on `workspaces.listed` | listing rule: complete profile (headline, subject, level, rate, online or in person) AND (does not teach minors OR ID verified). Enforced even if the owner edits `listed` directly | internal | yes | n/a |
| web_get_tutor(slug) | public profile of one tutor (no phone/email/ids; `id_verified` badge; `listed` flag so unlisted pages can be `noindex`) | service role | yes | todo |
| web_list_tutors(subject?, level?, limit?) | directory of LISTED tutors, filter by subject text and exact level, max 50 | service role | yes | todo |
| bot_log_thread_event(workspace, contact, event, reason?, staff_chat?) | one row in thread_events; parents of that business only; unknown events, long reasons and a staff chat on anything but resumed refused | service role | yes | n/a (bot) |
| bot_booking_source(workspace, booking) | the booking's `source` (`bot`, `web`, `crm`), or null when it isn't that business's booking; read only | service role | yes | n/a (bot) |
| bot_claim_notifications(limit?, lease_seconds?) | like bot_pending_notifications, but each alert returned is leased to the caller (default 2 min; `notifications.claimed_at`) | service role | yes | n/a (bot) |
| bot_due_reminder_targets(now?) / bot_claim_reminder / bot_release_reminder (booking, hours, channel, chat) | reminders per recipient: due ones not yet claimed; first caller wins; release when the send never reached Telegram. A booking is marked reminded once all its recipients are claimed | service role | yes | n/a (bot) |
| bot_session_get / bot_session_put / bot_session_delete | the bot's notes per chat: read unless expired; save with compare-and-set on `version` (expiry within a day, 16 kB max); delete | service role | yes | n/a (bot) |
| bot_seen_update(workspace, bot, update_id, hold_seconds?) / bot_update_done | a Telegram update held for the caller while handled (default 2 min); a resend in the hold is refused, one after it is the caller's; done = never again | service role | yes | n/a (bot) |
| bot_sessions_sweep() | deletes expired notes, updates older than 2 days, claims older than 8 days; Supabase Cron every 10 min | service role | yes | n/a |
| _bot_ping(path) + trigger on `notifications` | POSTs to the bot (Vault `kopi_bot_base_url` + path, header from Vault `kopi_bot_secret`); nothing sent while either is missing; never fails the insert. Cron: `/api/tick` every minute, `/api/health` every 5 min; `kopi-bot-cron-cleanup` daily (19:30 UTC) deletes these jobs' `cron.job_run_details` older than 7 days | internal | yes | n/a |
| bot_get_consent / bot_open_thread / bot_close_thread / bot_get_thread / bot_set_thread_data | consent record read; talk-to-staff state (staff actions checked per business) | service role | yes | n/a (bot) |
| web_allow(key, max, window_seconds) | shared rate limit for the public website | service role | yes | yes |
| phone_key(text) | normalises Singapore phone numbers (+65 optional) for matching; `contacts.phone_key` is kept up to date by a trigger | internal | yes | n/a |
| book_slot(slot, …) | legacy: books an old hand-posted slot | authenticated, service | yes | — |
| cancel_booking(booking, reopen) | legacy: cancels slot-based booking, reopens the slot | authenticated, service | no | — |
| cancel_service_booking(booking, enforce_cutoff) | cancels; customers (service role) blocked inside the cut-off (default 24h); staff and the booking's own provider never blocked. Returns cancelled/too_late/not_found/legacy | owner/admin, own provider, service role | yes | todo |
| reschedule_booking(booking, new_start, enforce_cutoff) | moves to a free time, same rules; clears reminders. Returns rescheduled/too_late/unavailable/not_found/legacy | same | yes | todo |
| staff_book(workspace, service, provider, start, name, phone?, email?, student_name?) | staff / own provider adds a booking: client matched by phone among the business's contacts (including people already on the bot, who then get the confirmation) or created; blank student = the booker; returns booking_id + client_on_bot; no consent is recorded; no rows if the time is gone or the service is another business's | authenticated, service | no | yes (dashboard) |

## Tests (in `supabase/tests/`, paste into SQL runner; each rolls back and prints PASS)

| File | Covers |
|---|---|
| rls_isolation.sql | workspace A cannot read/write B; provider sees no leads; stranger sees nothing |
| functions_and_provider_scope.sql | provider sees only own customers/bookings; create_workspace; book_slot + double-book |
| booking_claims.sql | code shape/hash-only/24h, lockout, claim moves exactly one booking, reminders reach the chat, single use, no duplicate child, expired/cancelled/foreign refused, signed-in users blocked |
| tutor_profiles.sql | only the owner edits, validation, minors-teaching tutor cannot list without a verified check (even via direct `listed` edit), tutor cannot verify themselves (function or table), rejection unlists, public reads show only safe fields, directory shows listed tutors only with subject/level filters, business workspaces get no profile, anon blocked |
| pilot_requests.sql | reply role check, used-once codes, consent before booking + record, PDPA contact, ids in My bookings, trial flag, level rule, one trial per child, minimum notice, thread open/close/data, anon blocked |
| audit_limits.sql | audit trail without values, per-business read, not editable, rate limit, reserved page names |
| self_booking.sql | adult books for themselves: blank student name = the booker (bot and web), no duplicate student record, explicit child name still works, nameless refused |
| web_booking.sql | business lookup, anyone/tutor times, consent + validation, phone matching, no duplicates, taken/foreign ids refused, anyone picks the least busy tutor, web never attaches to a bot user's contact, alerts, signed-in users blocked |
| staff_invites.sql | who can invite, hash-only storage, replace-on-reissue, single use, expiry, lockout, admin chat not downgraded, list, one-person revoke, rotation cancels unused invites |
| bookable_buffers.sql | break after a booked lesson (even for another service), business-wide gap, 75-minute stepping, ignores garbage/negative settings |
| bookable_times.sql | hours, off, extra, bookings, buffer, group capacity, access, range limit |
| book_service.sql | books free time, refuses taken/off-grid/outside/past/inactive, owner yes, provider no |
| team_and_cancel.sql | add_member, workspace_team, cancel/reschedule with cut-off, own-provider and stranger rules |
| bot_staff_side.sql | FAQ/info scope, who hears each alert (booking/cancel/reschedule by parent/tutor), no false cancel on reschedule, leads, messages and replies, tutor linking, hours/leave/extra weeks, tutor week, outbox blocked for signed-in users |
| bot_reminders_summaries.sql | 24h then 2h, no instant reminder for late bookings, smallest hour only, no-chat parent skipped, past/cancelled/far ignored, daily schedule timing/once per day/per audience, signed-in users blocked |
| bot_list_students.sql | a parent's children by name with levels, level_set_at (not moved by other changes, bad custom value ignored), another parent's not listed, another business's not listed (either way), empty for no children / unknown id / a student id, browser roles blocked |
| bot_parent_functions.sql | contacts reuse/isolation, consent, services/times scoping, booking + student contact, double-book, foreign contact/service/provider refused, my bookings, cancel/reschedule ownership + cut-off, leads, notify targets, signed-in users blocked |
| bot_find_contact.sql | unknown chat gives no row and creates none, placeholder, latest consent version, has_phone true/false (blank = none, no phone column returned), another business / channel / a student gives nothing, browser roles blocked |
| bot_thread_events.sql | every event its own row with its reason / staff chat, empty reason = null, student / another business's parent / unknown id / made-up event / long reason / staff chat on a non-resume refused with nothing written, another business's rows separate, deleting the parent removes its events, browser roles (even the owner) can't call it or read / write the table |
| bot_hosting.sql | wake-ups (none without Vault values, one per insert statement), alert leases, reminders per recipient (claim, release, mark once all claimed, a late release), notes (versions, expiry, size, other business), updates (hold, resend dropped, done, a request that died), sweep, cron jobs, browser roles blocked |
| front_desk_role.sql | front desk sees and edits customers and bookings but can't delete, change a chat link, rename the business or add members; staff edit only the customer they serve and never the chat link; another business's front desk sees nothing of ours; admin adds a front desk, a made-up role is refused |
| customer_record.sql | account owner (same business only; front desk sets it, staff can't), marketing consent time follows the switch and staff can't flip it, source values, follow-ups (front desk all, staff only on their own customers, never another business), documents table and path scope, team list for members only |
| team_access.sql | invites (owner/admin only, admin invites owner-only, one email one use, expiry, revoke, replace), secret never stored or readable, join preview for anon, accept (wrong email refused, links tutor profile, single use), role changes and removal rules, clean-up, other business untouched |
| closed_days.sql | close writes tagged offs for active tutors only, a tutor's own leave is kept and survives reopening, existing bookings counted not cancelled, front desk can read not close, past/duplicate/far-future refused, other business sees nothing |
| customer_fields.sql | who can define and fill boxes, hidden-from-staff boxes and answers invisible to staff, staff only their own customers, answer type checks, duplicate and 30-box limits, other business sees nothing |
| bot_sessions_service_only.sql | no policy left, signed-in and anon have no select, a tutor can't read or delete the notes, the owner can't read them, the service role still reads and writes |
| bot_booking_source.sql | each source as saved, another business's booking (both ways) / unknown / null id give null, read only (bookings unchanged), signed-in and anon refused |
| staff_threads_read.sql | an owner reads only their own business's threads, can't change, delete or add any, a tutor sees none, another business's owner sees only theirs, signed-out visitors refused |
| workspace_types.sql | design and general start with their own words and no sample services or subjects, tuition keeps its words and starter services, an unknown type is refused |
| staff_book.sql | new client created, same phone in another format reuses the same person, a client already on the bot is reused and told, double booking / outside hours / another business's service give no rows, blank name / bad phone / bad email refused, no-phone client reused by name, provider may book only their own calendar (book_service too), another business's owner and signed-out visitors refused |
| providers_write.sql | owner and admin can add, rename, hide and remove their own business's providers, a plain provider can read but not add, rename, hide or delete anyone (not even themselves), another business can't see or change them, signed-out visitors refused, create_workspace still seeds a solo provider |
| error_codes.sql | every raise of a recognised message has its code; web_book with a blank name returns the old message and hint name_required |
| bot_set_student_level.sql | own child saved (trimmed, time written, other custom kept), confirm again, another parent / business / unknown id = not_found and unchanged, empty or long level and no consent refused, audited, browser roles blocked |
| main_bot_routing.sql | slugs + constraints, deep link / remembered / ask routing, listed vs unlisted search, switching, role never downgraded, unlock + lockout, business-bot ignores start param, no plan self-upgrade, codes hidden, rotation |
| channels.sql | owner-only connect, reconnect in place, secrets hidden from browser roles, no hijack across workspaces, service-role resolve/token, disabled channel inert, remove deletes the Vault secret |
| bookings_no_overlap.sql | exclusion constraint: partial/exact overlap refused, back-to-back and other providers fine, cancelled/late-cancelled/group seats do not block |
| add_member_roles.sql | admin adds provider, not admin/owner; owner adds admin; solo refused; provider/stranger refused |
| workspace_templates.sql | three templates: labels, starter services, subjects, solo provider, bad template refused |

## Blueprint alignment (checked 2026-11-27 against docs/blueprint-v1.pdf)

Matches: workspaces (type/template/plan/labels/branding/rules in `settings`), members with a role per workspace and one login in many workspaces, providers/services/availability/bookings, group capacity, buffer, 24h cancel cut-off, owner/admin/provider permissions (provider sees only own customers/bookings, leads owner/admin only, settings owner only), solo provider = owner + provider, three templates, Singapore timezone default, attendance values (late_cancelled added 2026-11-27).

Differences a bot builder should know about:

| Blueprint says | Built | Plan |
|---|---|---|
| `members, roles` tables, editable roles | fixed 3 roles in a check constraint, no `roles` table | later (custom roles); bot only needs owner/admin/provider |
| Invite by email (owner or admin, p.3) but Settings is owner-only (p.3 table) | **Decided 2026-11-27: owner or admin can add providers; only the owner adds admins; solo has no team.** Existing logins only | email invite later |
| `contact_links` typed links | only `contacts.parent_id` | later |
| Pipelines + editable stages (open/won/lost) | `leads` with 5 fixed stages | leads module |
| Rules: book-ahead window, deposit | cancel cut-off and buffer only | when booking page needs them |
| Slots replaced by availability | old `slots` table still exists (nothing uses it; the contract does not expose it) | drop it in a later cleanup migration |
| Super-admin view, logged access | not built | Core platform, before first client |
| Audit log, consent per contact, export/delete, encrypted channel tokens | not built | PDPA step, before first paying client |
| Singapore database | dev is Seoul | prod project in Singapore before real data |
| Packages, invoices, HitPay, Inbox/conversations, tasks, automations, AI, matching | not built | later phases (blueprint leaves them out of Phase 0 too) |

## Decisions log

| Date | Decision | Differs from blueprint? |
|---|---|---|
| 2026-11-27 | Owner **or admin** can add providers; only owner adds admins; solo workspaces have no team | Resolves a blueprint contradiction |
| 2026-11-28 | **One shared Kopi Labs bot** for all customers (plus optional per-business bots). Customer arrives via a business deep link (`?start=<slug>`), is remembered, or picks/searches a business. Tutors/admins unlock with codes | **Yes**: blueprint says each business connects its own bot; shared bot only for match requests. **Tell the bot builder.** |
| 2026-11-28 | Door with no business = "find me a tutor" (matching, January): short quiz (subject, level, area/online; then budget, times, goal, group/1-to-1), shortlist, parent picks. Naming a company skips the quiz | Extends blueprint matching |
| 2026-11-28 | Company tutors may appear in matching **only if the company and the tutor opt in**, same scoring as independents, labelled with the company name, company accepts the request first | Extends blueprint (matching was independents only) |
| 2026-11-29 | **Staff recognition in the bot = unlock codes** (`/admin CODE`, `/tutor CODE`) for the pilot. A chat unlocks once and is remembered (`chat_links`) across messages and restarts, so `route_chat` returns its role every time and there is nothing to "resume". No Telegram id is stored on `members` (there is no such column). Rotating the codes sends every tutor/admin chat back to parent. Later, once the web app exists: a one-time "link my account" code binds a Telegram chat to a `members` row so role and removal follow the team | Blueprint silent |
| 2026-11-29 | **Staff access upgraded to personal invites ("A+")**, superseding the shared-code-only row above: an admin chat creates a single-use, 48-hour invite for one named tutor; the tutor opens `t.me/<bot>?start=join_<code>` and is staff already linked to their own profile. Only a hash of the code is stored. Admins can list and remove one person. Shared `/tutor` `/admin` codes remain as a fallback and for admins. Later: "link my account" from the web app | Blueprint silent |
| 2026-11-30 | **Parents link web and Telegram with a one-time claim link, not a login**: after a web booking the page shows "Get reminders on Telegram" (`?start=claim_<code>`), which moves that one booking into the chat. Web and bot contacts are otherwise never merged automatically. Risk review: leaked link = a stranger could see one child's lesson, so single use, <= 24h, hash-only, first-name-only in the bot, no-store pages | Blueprint silent |
| 2026-12-02 | **Students are not only children**: A-level, uni, language and music students book for themselves. A blank student name on `bot_book`/`web_book` means "the booker is the student" (no schema change; the student record still sits under the booker's contact; alerts show the same name as student and parent). Pages and the bot should ask "Who is the lesson for? Me / my child" and wording follows. Tutors' kids-safety ID check should apply only to tutors who teach minors | Extends blueprint (assumes parent + child) |
| 2026-12-03 | **Independent tutor = a solo workspace** (already existed) plus a `tutor_profiles` row. **Listing** (shown in search/directory/matching) needs a complete profile, and an ID check "verified" if they teach minors; tutors who only teach adults (uni, A-level, adult learners) list without it. The tutor can request the check but only the platform owner sets the result (manual for now). The tutor's own booking link works even when unlisted, so the check gates Kopi Labs recommending them, not their own students | Extends blueprint (ID check was for all independents) |
| 2026-12-07 | **Bot per centre** (blueprint p.11; confirmed by Rif). The shared Kopi Labs bot stays for matching, demos and independent tutors. Replaces the 28 Nov 'one shared bot' default. Until Settings → Channels exists, Kopi Labs connects a centre's bot with `set_channel` using the service role (migration 20261207110000) | Back to blueprint |
| 2026-12-16 | **Only staff change providers.** The old `tutors_all` rule let any member (even a plain tutor) rename or delete every provider through the API; found while building the dashboard Settings screen and proven with a test. Now: members read, owners/admins write (`providers_staff_write`). A tutor edits only their own working hours (`availability_rules`). | |
| 2026-12-07 | Pilot rules from the bot builder: consent required before a bot booking; trial flag, level rule, one trial per child; minimum notice (customers only); talk-to-staff state lives in the database; the parent may end it | Mostly proposals beyond blueprint |
| 2026-11-29 | Breaks between lessons: a booked lesson keeps the tutor busy for its own service buffer after it, and a business can set `settings.buffer_between_bookings_min` as a default gap; free times step by lesson length + the larger break | Matches blueprint p.5 ("buffer between bookings") |
| 2026-11-28 | Monetisation of company referrals: **undecided** (options: free perk, small referral fee, higher plans only). Think before January | Open |

## Verification against industry practice (2026-11-27)

Checked with the Supabase security + performance advisors on the dev project, Supabase's RLS performance guide, Postgres double-booking write-ups, and Cal.com / Calendly availability docs.

| Area | Finding | Status |
|---|---|---|
| Double-booking | Standard practice is a DB exclusion constraint (`btree_gist` + `tstzrange`), not only a lock; our lock did not cover direct inserts by staff or the bot | **Fixed**: `bookings_no_overlap` (+ `exclusive` flag, false for group seats); lock kept for friendly `null` |
| Availability model | Weekly schedule + date overrides + buffers matches Cal.com/Calendly. They also have minimum notice, booking window and a slot interval separate from duration | Logged below as gaps; not needed for the pilot |
| Multi-tenant | One schema + `workspace_id` + RLS is the standard Supabase pattern | OK |
| Unindexed foreign keys (17) | Policies and joins filter on them | **Fixed** |
| `members_delete` re-evaluated `auth.uid()` per row | Advisor WARN | **Fixed** |
| 11 SECURITY DEFINER functions callable by signed-in users via `/rest/v1/rpc/...` | Public-facing ones check access inside and are meant to be callable. The four helpers (`is_member/is_owner/is_staff/is_own_provider`) are not meant to be an API | Deferred: move helpers to a non-exposed `private` schema (needs every policy rewritten) |
| 45 "multiple permissive policies" warnings | Staff + provider policies overlap; policies are not scoped `to authenticated` | Deferred: cleanup migration (performance only, not correctness) |
| RLS policies call `is_member(workspace_id)` per row | Fine at pilot size; at scale switch to `workspace_id in (select ...)` sub-selects | Deferred until real data volume |
| Bot uses the service role (bypasses RLS) | Tenant isolation then depends on the bot passing the right workspace. Safer: a `channels` table (workspace, channel type, encrypted token / Vault secret, webhook secret) and bot functions that resolve the workspace from the channel | **Add `channels` before the bot functions** (blueprint also requires encrypted channel tokens) |

## Known gaps

- Web booking page: no email/SMS confirmation, no parent self-service cancel/reschedule link, no deposit/payment, no rate limiting in the database (the page's server must add it). A stranger can create web contacts and book real free times by typing a phone number; the next safeguards are rate limits and, later, a phone/email verification step.

- **Replay from scratch is proven (2026-11-28):** on a clean local Supabase (`supabase start`, `supabase db reset`) all 17 migrations apply in order, the seed loads, and `bash supabase/run_tests.sh` passes all 13 test files, run whole in one go. The `kopi_hub_demo_data` migration is deliberately absent from the repo (a later migration drops its function with `if exists`). The hosted dev project is Seoul and dev-only.
- Security bug found by that replay and fixed in `20261128130000`: `set_channel` let a business owner overwrite the shared bot's token (NULL comparison). The `channels.sql` test now covers it.
- Tutor profiles: no photo, no document upload for the ID check (manual by Rif), no reviews, no email to the tutor when approved; a tutor who teaches minors can still share their own booking link before the check; only solo workspaces have profiles; sign-up itself is Supabase Auth + `create_workspace(name, 'solo')`, with no screen yet.
- Still open from the bot builder's list (not pilot blocking): save a chat's business only after consent (#34, #36), delivery tracked per chat with a failed call (#38), staff swipe-reply and claiming a thread (#48-50), lead at first contact and pipelines (#4-8). A centre with its own bot is still reachable on the shared bot.
- Alerts only fire for changes made through the functions (bot, cancel/reschedule) and for inserts; staff editing a booking's time directly in the CRM does not alert anyone yet.
- Tutor identity in the bot is "whoever has the tutor code picks their name". Removing one person is now possible (`bot_revoke_staff_chat`), but only admin chats can do it, and a staff member who also has the shared code can unlock again until the owner rotates the codes.
- With a business gap (e.g. 10 min) free times are 15:00, 16:10, 17:20...; a business that wants round hours should leave the gap at 0 and build breaks into tutors' weekly hours.
- The morning-schedule test only meaningfully checks one business; the other-business case has no admin chat so it passes trivially.
- CI (`.github/workflows/tests.yml`) replays the database, runs the SQL tests and builds the web app on pushes to main and on pull requests.
- Audit log: reading data is not logged, changes by the bot or website are recorded as 'server' without saying which chat, and there is no retention rule.
- Seed businesses are inserted directly, so only `bright-minds` has the full `settings` keys.

- Phone-number match on the shared bot ("are you a parent at X?") not built; needs phone normalisation and a confirm step.
- Unlock codes are shared secrets in a chat: anyone holding the admin code gets admin in the bot. Rotation exists; per-person invites would be stronger.
- A tutor code identifies the workspace but not *which* tutor; the bot still needs "which tutor are you?" (to be built with the tutor flow).
- Tutor and admin codes of different workspaces could in theory collide across columns (each column is unique; astronomically unlikely with 10 random chars, older 8-char codes less so). Rotate codes on existing workspaces.

- Real two-connection concurrency is still untested (tests run in one session); the exclusion constraint now guarantees no overlap regardless.
- No booking-window or slot-interval settings (Cal.com has both); fixed grid for now. Minimum notice exists (`settings.min_notice_minutes`).
- Bookings inserted directly for a group service must set `exclusive = false`, or the constraint treats them as one-to-one.
- `provider_services` does not check provider and service belong to the same workspace.
- `add_member` cannot invite someone without a login yet.
- No book-ahead window, cancel cut-off or deposit rules in the engine.
- Fixed slot grid (length + buffer); no 15/30-minute option.
- Cancel/reschedule do not notify anyone; the bot must message parent/tutor after a `cancelled`/`rescheduled` result.
- Legacy slot-based bookings return `legacy` from the new cancel/reschedule; they go away when the bot is ported.
- Tests are pasted by hand; no CI yet.
- Demo data loader dropped; rewrite for pitches if wanted.

## Deferred until the frontend flow is known

- Auto-ping admin when a customer hits `too_late` (so staff see the attempt without the parent tapping "Talk to staff").
- No-show / late-cancel fees (salon template).

## Next backend steps

Split: Rif builds the backend; a friend builds the bot from the blueprint. Backend first; the bot contract is generated from this list afterwards.

1. ~~Cancel/reschedule with cancel cut-off (24h)~~ done.
2. ~~Templates (tuition/salon/clinic)~~ done.
3. ~~`channels` table (Vault tokens, resolve workspace from channel)~~ done. ~~Shared-bot routing~~ done. ~~Parent bot functions (contact, consent, services, times, book, my bookings, cancel/reschedule, lead, notify targets)~~ done. **Bot backend complete (2026-11-28):** staff side (info/FAQ, messages, alert outbox, tutor flow) and timers (reminders, morning schedule) done. Handover for the bot builder: `CLAUDE.md`, `docs/BOT_CONTRACT.md`, `supabase/seed.sql`, `supabase/run_tests.sh`.
4. ~~Independent provider sign-up + profile~~ backend done (2026-12-03). Still to do: the sign-up and profile screens (the first web login), a way to review ID checks (today: SQL / `admin_set_id_check`), tutor photo upload, price per service on the tutor page, email confirmation, public tutor reviews.
5. Prod (Singapore) project, PDPA basics (consent per contact, audit log); then frontend.
