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

## Tables

| Table | Holds | Who can touch it (RLS) | UI |
|---|---|---|---|
| workspaces | business or solo provider: type, template, plan, labels, branding, settings | members read; owner updates | todo |
| members | login ↔ workspace with role owner/admin/provider | members read; owner deletes others | todo |
| providers | tutors/stylists; optional `user_id` login link | members | todo |
| services | what is sold: length, price, buffer, capacity, mode | members read; owner/admin write | todo |
| provider_services | who delivers which service | members read; owner/admin write | todo |
| availability_rules | weekly hours per provider | members read; owner/admin or that provider write | todo |
| availability_exceptions | leave (`off`) and extra hours | same as rules | todo |
| contacts | parents/students | owner/admin all; provider reads only customers they have bookings with | todo |
| channels | a workspace's Telegram/WhatsApp/Instagram connection: type, external id (bot id / phone_number_id / page id), status. Token lives in Vault; webhook secret and secret ref are hidden from browser roles (column grants) | owner/admin read the safe columns; writes only via functions; service role all | todo (Settings → Channels) |
| leads | pipeline | owner/admin only | later |
| bookings | lessons: service + provider + time | owner/admin all; provider reads/updates own | todo |
| slots | old hand-posted slots (bot only, going away in week 3) | members | — |
| subjects, faq, custom_fields | tuition setup | members | later |
| activity | notes/timeline | owner/admin all; provider reads/adds on visible contacts | later |
| bot_sessions, bot_kv | bot state | read: members; write: service role | — |

Not built yet: packages, invoices, payments, conversations, messages, tasks, automations, audit_log,
provider_profiles, match_requests, match_offers, fees, subscriptions, reviews, reports.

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
| book_slot(slot, …) | legacy: books an old hand-posted slot | authenticated, service | yes | — |
| cancel_booking(booking, reopen) | legacy: cancels slot-based booking, reopens the slot | authenticated, service | no | — |
| cancel_service_booking(booking, enforce_cutoff) | cancels; customers (service role) blocked inside the cut-off (default 24h); staff and the booking's own provider never blocked. Returns cancelled/too_late/not_found/legacy | owner/admin, own provider, service role | yes | todo |
| reschedule_booking(booking, new_start, enforce_cutoff) | moves to a free time, same rules; clears reminders. Returns rescheduled/too_late/unavailable/not_found/legacy | same | yes | todo |

## Tests (in `supabase/tests/`, paste into SQL runner; each rolls back and prints PASS)

| File | Covers |
|---|---|
| rls_isolation.sql | workspace A cannot read/write B; provider sees no leads; stranger sees nothing |
| functions_and_provider_scope.sql | provider sees only own customers/bookings; create_workspace; book_slot + double-book |
| bookable_times.sql | hours, off, extra, bookings, buffer, group capacity, access, range limit |
| book_service.sql | books free time, refuses taken/off-grid/outside/past/inactive, owner yes, provider no |
| team_and_cancel.sql | add_member, workspace_team, cancel/reschedule with cut-off, own-provider and stranger rules |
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
| Slots replaced by availability | old `slots` table still exists (legacy bot only) | drop after bot port |
| Super-admin view, logged access | not built | Core platform, before first client |
| Audit log, consent per contact, export/delete, encrypted channel tokens | not built | PDPA step, before first paying client |
| Singapore database | dev is Seoul | prod project in Singapore before real data |
| Packages, invoices, HitPay, Inbox/conversations, tasks, automations, AI, matching | not built | later phases (blueprint leaves them out of Phase 0 too) |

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

- Real two-connection concurrency is still untested (tests run in one session); the exclusion constraint now guarantees no overlap regardless.
- No minimum-notice, booking-window or slot-interval settings (Cal.com has all three); fixed grid for now.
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
3. ~~`channels` table (Vault tokens, resolve workspace from channel)~~ done. Next: bot + booking-page functions, all keyed by the workspace that `resolve_channel` returns: get-or-create contact, list services/providers, my bookings, trial leads, reminders due, daily schedule, messages table ("talk to staff").
4. Independent provider sign-up + profile (provider_profiles).
5. Prod (Singapore) project, PDPA basics (consent per contact, audit log); then frontend.
