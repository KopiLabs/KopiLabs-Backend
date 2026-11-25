# Kopi Labs

Shared CRM for Singapore SMEs that sell time (tuition, salon, clinic). See `docs/blueprint-v1.pdf`.

- `bot/` — Telegram/WhatsApp booking bot (Python). Single-centre SQLite for now; moves to Supabase workspaces.
- `web/` — Next.js app: CRM, booking page, provider sign-up (not started).
- `supabase/migrations/` — database changes, migration files only.

Branches: `main` is live; every change goes through a PR.
