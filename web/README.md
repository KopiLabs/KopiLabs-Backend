# Kopi Labs web (dummy skeleton)

Next.js (App Router, TypeScript). **The pages are unstyled placeholders on purpose**: replace them with the real UI. The part to keep is the server side: `src/lib/db.ts` and `src/app/api/**`. They call the database with the service role key, so the browser never sees it. Contract: `docs/WEB_CONTRACT.md`.

## Run
```
cp .env.example .env.local     # SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY (server only), TELEGRAM_BOT_USERNAME
npm install && npm run dev      # http://localhost:3000
```
Local backend for testing: from the repo root `supabase start && supabase db reset` (seed business: `bright-minds`).

## What your UI calls (all JSON, no login)
| Endpoint | Does |
|---|---|
| `GET /api/b/<slug>` | Business **or independent tutor** (a tutor is a one-person business): `{slug, business{name,address,hours,labels,branding,levels,cancel_cutoff_hours,...}, services[{id,name,duration_min,price_cents,mode,capacity,providers[{id,name}]}], tutor|null}`. 404 `not_found`. `tutor` has headline, bio, subjects, levels, areas, rate, `id_verified`, `listed` (add `noindex` when false). |
| `GET /api/b/<slug>/times?service=<uuid>&from=YYYY-MM-DD&to=YYYY-MM-DD[&provider=<uuid>]` | Free times, max 31 days. No `provider` = "anyone": one row per start, `tutors_free` = how many tutors can take it. |
| `POST /api/b/<slug>/book` | Body `{service_id, start_at, provider_id\|null, name, phone, email?, student_name?, level?, mode?, consent}`. `start_at` must be a returned `start_at`. **`student_name` empty = the person booking is the student (adult learners):** label the field "Your name". `consent` must be `true` (show the privacy notice with a tick box). Returns `{booking_id, provider_name, telegram_link}`; `telegram_link` is the "Get reminders on Telegram" button target. Errors: `409 slot_taken` (reload times), `400` with a readable message, `429 slow_down`. |
| `GET /api/tutors?subject=&level=&limit=` | Directory of **listed** independent tutors. `level` is one of Primary, PSLE, Secondary, O-level, N-level, IP, JC / A-level, IB, Polytechnic, University, Adult learner. |

The workspace id is never sent by the browser: the server turns the slug into the workspace.

## Rules to keep (claim link)
The `/book` response contains a one-time claim link. It is sent with `Cache-Control: no-store` and `Referrer-Policy: no-referrer`. Show it only on the confirmation screen; never log it, never put it in analytics or a URL, never email it.

## Not built / do before launch
- Real design and copy (homepage, booking page, tutor pages). The dummy homepage must only list what is live (see `docs/BACKEND.md`).
- Rate limiting is counted in the database (`web_allow`, via `src/lib/limit.ts`): 5 bookings per 10 minutes and 60 time lookups per minute per address. It slows one sender, not many; add a bot check on `/book` before launch.
- No email confirmation, no manage/cancel on the web (the claim link covers Telegram), no payments.
- Tutor sign-up and profile screens (Supabase Auth in the browser, then `create_workspace(name, 'solo')` and `save_tutor_profile`; see `docs/BACKEND.md`), and the owner dashboard.
- The slug `tutors` is not reserved in the database, so a business named that would be shadowed by `/tutors`. Reserve it (and `login`, `signup`, `privacy`, `terms`) in a migration before launch.
- Production Supabase must be the Singapore project before real clients.
