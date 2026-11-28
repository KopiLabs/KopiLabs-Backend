# Kopi Labs: orientation for Claude Code

Shared CRM for Singapore SMEs that sell time (tuition first; salon and clinic templates later). Rif builds the backend
(`supabase/`), a teammate builds the chat bot (`bot/`). The product plan is `docs/blueprint-v1.pdf` (kept out of git; ask Rif).

## Read first
1. `docs/BOT_CONTRACT.md`: every function the bot can call, with arguments, results, errors and flows. **This is the spec for the bot.**
2. `docs/BACKEND.md`: living inventory of tables, functions, migrations, tests, decisions and known gaps.

## Who owns what
- `bot/` : the bot (Python). Owned by the bot builder. `bot/kopibot/` is the old single-centre SQLite prototype, kept only as a reference for conversation flows, wording and the scripted tests; the new bot talks to Supabase through the contract, with no direct table access.
- `supabase/` : migrations, tests, seed. **Owned by Rif. Do not edit migrations or tests.** If the bot needs something the contract does not offer, write down exactly what (inputs, outputs, when it is called) and ask Rif; do not work around it with raw table writes.
- `web/` : the web app (not started).

## Rules
- The bot calls the database only through the RPC functions in the contract, with the service role key from `.env`. That key bypasses all security, so it never goes in git, logs, a browser, or a chat message.
- Always call `route_chat` first on each incoming message and use the workspace it returns; never mix workspaces.
- Work on a branch (`bot/<topic>`), open a pull request, Rif reviews. `main` is live.
- Never commit `.env` files, tokens, or customer data. All sample data is fake.

## Run it locally (no shared database needed)
```
supabase start && supabase db reset     # Docker + Supabase CLI; applies migrations and supabase/seed.sql
bash supabase/run_tests.sh              # every SQL test should print PASS
cp bot/.env.example bot/.env            # fill SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY from `supabase status`
```
Seed: business `bright-minds` (tutor code `TUTOR2027`, admin code `ADMIN2027`), unlisted `glow-salon`, shared bot id `123456789` (fake token).

## Style
Keep changes small and tested; match the existing code. Explain results plainly and say what was not checked.
