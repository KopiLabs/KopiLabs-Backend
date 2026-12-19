# Kopi Labs

Shared CRM for Singapore SMEs that sell time (tuition, salon, clinic): bookings, a chat bot, a booking page, and a
free account for independent tutors. Plan: `docs/blueprint-v1.pdf` (not in git).

| Folder | What |
|---|---|
| `supabase/` | Database: migrations, SQL tests, seed data, local config. Owned by Rif. |
| `bot/` | The Telegram/WhatsApp bot, built from the blueprint against the contract. |
| (website) | Lives in [`KopiLabs/kopilabs-website`](https://github.com/KopiLabs/kopilabs-website). |
| `docs/` | `BOT_CONTRACT.md` (what the bot may call), `BACKEND.md` (living inventory and decisions). |

**Building the bot?** Read `CLAUDE.md`, then `docs/BOT_CONTRACT.md`. Run the backend locally with
`supabase start && supabase db reset` (Docker + Supabase CLI) and check it with `bash supabase/run_tests.sh`.

Branches: `main` is live; every change goes through a pull request.
