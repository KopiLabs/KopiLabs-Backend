# Kopi Labs: orientation for Claude Code

Shared CRM for Singapore SMEs that sell time (tuition first; salon and clinic templates later). Rif builds the backend
(`supabase/`), a teammate builds the chat bot (`bot/`). The product plan is `docs/blueprint-v1.pdf` (kept out of git; ask Rif).

## Read first
1. `docs/BOT_CONTRACT.md`: every function the bot can call, with arguments, results, errors and flows. **This is the spec for the bot.**
2. `docs/BACKEND.md`: living inventory of tables, functions, migrations, tests, decisions and known gaps.

## Who owns what
- `bot/` : the bot. Owned by the bot builder, built from scratch from the blueprint (language and libraries are their choice). It talks to Supabase only through the contract, with no direct table access.
- `supabase/` : migrations, tests, seed. **Owned by Rif. Do not edit migrations or tests.** If the bot needs something the contract does not offer, write down exactly what (inputs, outputs, when it is called) and ask Rif; do not work around it with raw table writes.
- `web/` : the web app (Rif). The booking page is specified in `docs/WEB_CONTRACT.md`.

## Rules
- The bot calls the database only through the RPC functions in the contract, with the service role key from `.env`. That key bypasses all security, so it never goes in git, logs, a browser, or a chat message.
- Always call `route_chat` first on each incoming message and use the workspace it returns; never mix workspaces.
- Work on a branch (`bot/<topic>`), open a pull request, Rif reviews. `main` is live.
- Never commit `.env` files, tokens, or customer data. All sample data is fake.

## Pull requests from the bot builder (`bot/<topic>` branches)

The bot builder may propose backend changes the bot needs, by pull request
only. There is no branch protection, so this is an agreement. The bot
builder is an org owner but uses those rights only for `bot/` branches, PRs,
labels and issues, and merging low-risk PRs under the 2-day rule: never
`main`, settings, members, secrets or Actions.

- **What they may add:** new files only, `supabase/migrations/<timestamp>_bot_<topic>.sql`
  and `supabase/tests/bot_<topic>.sql`, plus updates to `docs/BACKEND.md`
  and `docs/BOT_CONTRACT.md`. They never edit existing migrations or tests,
  never push to `main`, and never touch the online Supabase project.
- **Low-risk PR:** only adds new `bot_*` functions (no table changes,
  replaces none of your functions). If the CI `database` job passes and you
  haven't replied in **2 days**, the bot builder may merge it. The `web` job
  can fail for reasons unrelated to the PR; the PR says so if it does.
- **Risky PR:** changes a table, a trigger, or replaces any existing
  function. **Always waits for your review.**
- **Every PR description says:** what it does, what it touches (tables,
  functions), low-risk or risky, how it was tested (`bash supabase/run_tests.sh`
  locally and CI). It is rebased on the latest `main`.

### Reviewing a `bot/` PR

1. Check the label is honest: a "low-risk" PR has only `create function public.bot_...`
   (and its `revoke` / `grant` to `service_role`), no `alter table`, no
   `create or replace` of an existing function, no trigger.
2. Every new function: `security definer`, `set search_path = public`, scoped
   to `p_workspace` (never returns another workspace's rows), executable by
   `service_role` only.
3. The test rolls back and ends with `PASS`, and covers another workspace's
   data not being returned.
4. `docs/BACKEND.md` and `docs/BOT_CONTRACT.md` are updated.

### When you change something the bot uses

**Tell Winston** (before merging if you can) when you change or remove a
`bot_*` function, change its arguments, results or refusal messages, or
change a table the bot relies on (`contacts`, `bookings`, `services`,
`providers`, `chat_links`, `channels`, `notifications`, `staff_threads`,
`consent_records`, `workspaces`). The bot keeps a map of which of its parts
use each of these and re-checks them after your commits.

## Run it locally (no shared database needed)
```
supabase start && supabase db reset     # Docker + Supabase CLI; applies migrations and supabase/seed.sql
bash supabase/run_tests.sh              # every SQL test should print PASS
cp bot/.env.example bot/.env            # fill SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY from `supabase status`
```
Seed: business `bright-minds` (tutor code `TUTOR2027`, admin code `ADMIN2027`), unlisted `glow-salon`, shared bot id `123456789` (fake token).

## Style
Keep changes small and tested; match the existing code. Explain results plainly and say what was not checked.
