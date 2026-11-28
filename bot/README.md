> **Old prototype (single centre, SQLite).** Kept as a reference for conversation flows, wording and the scripted tests. The new bot is built against the Supabase backend: read `/CLAUDE.md` and `/docs/BOT_CONTRACT.md` first.

# Kopi Labs — Tuition Centre Bot

A chat assistant for tuition centres that runs on **Telegram** and **WhatsApp** from one codebase.

It replaces the messy "tutors and parents PM each other in a Telegram group" way of planning lessons:

| Who | What they can do |
|---|---|
| **Parents / students** | Ask questions (fees, location, online lessons…), sign up for a **free trial**, **book** a lesson from tutors' open slots, **reschedule / cancel** themselves, talk to staff |
| **Tutors** (`/tutor CODE`) | Add available slots (once or weekly), see their schedule, remove a slot, cancel a lesson (parent is told automatically) |
| **Admin** (`/admin CODE`) | Gets every booking, cancellation, trial lead and parent message; views today / next 7 days; marks leads contacted; replies to parents with `/reply` |
| **Automatic** | Reminders to parent **and** tutor (24h + 2h before), a morning schedule for admin and each tutor |

Optional: with an Anthropic API key, questions the FAQ can't match get an AI answer that uses **only** the centre's own info, and anything it can't answer goes to staff.

---

## 1. Try it in 2 minutes (no tokens needed)

Needs Python 3.11+.

```bash
cd kopibot
python -m venv .venv
source .venv/bin/activate          # Windows: .venv\Scripts\activate
pip install -r requirements.txt

python -m kopibot seed             # adds sample tutor slots for the next 7 days
python -m kopibot cli              # chat with the bot in your terminal
```

In the simulator: type normally, or type a **number** to press a button.

```
:as tan          → become another person (e.g. a tutor)
/tutor TUTOR2027 → link as a tutor      /admin ADMIN2027 → become admin
:as parent1      → back to the parent
:time +1d        → jump the clock forward (reminders fire)
```

## 2. Go live on Telegram (free, best for pilots)

1. In Telegram, message **@BotFather** → `/newbot` → copy the token.
2. `cp .env.example .env` and paste it as `TELEGRAM_BOT_TOKEN=...`
3. `python -m kopibot serve`
4. Open your bot in Telegram and say **hi**. On the centre staff's phones, send `/admin ADMIN2027` and tutors send `/tutor TUTOR2027`.

That's it: no server or domain needed, because Telegram is polled.

## 3. Go live on WhatsApp (Cloud API)

The same bot works on WhatsApp. It needs a few one-time Meta steps:

1. Create a Meta Business account and a WhatsApp app at developers.facebook.com.
2. Add a phone number (it can't already be on the WhatsApp app). Copy the **Phone number ID** and create a **permanent access token** (System User).
3. Put them in `.env` as `WHATSAPP_TOKEN` and `WHATSAPP_PHONE_NUMBER_ID`, and pick any `WHATSAPP_VERIFY_TOKEN` word.
4. Deploy (see below) so the bot has a public HTTPS address, then in Meta's webhook settings use
   `https://YOUR-DOMAIN/webhook/whatsapp`, with the same verify word, and subscribe to **messages**.

**Important WhatsApp rule:** you can message someone freely only within 24 hours of their last message.
Reminders sent outside that window need a pre-approved **message template**. For pilots, Telegram avoids this.
Before charging a client for WhatsApp, create a "lesson_reminder" template in Meta and switch reminders to use it.

On WhatsApp, 1–3 options show as buttons, 4–10 as a "Choose" list, and longer lists as numbered text (people reply with the number).

## 4. Set it up for a new client

Edit **only** `config/centre.yaml`:

- centre name, address, hours, **tutor_code** and **admin_code** (change these for every client!)
- levels, subjects, tutors (which subjects/levels each teaches)
- slot times, durations, cancellation cut-off, reminder timing
- FAQ answers and keywords
- trial-class options

The bot checks the file on start-up and tells you if, say, a tutor lists a subject that doesn't exist.

## 5. Deploy (runs 24/7)

Any host that runs a Python process works. Easy options:

- **Railway / Render / Fly.io**: start command `python -m kopibot serve`, set the `.env` values as environment variables, and attach a small volume for `data/` (the SQLite database).
- **A spare PC or a S$5/month VPS**: run `python -m kopibot serve` with a process manager like `pm2` or `systemd`.

Health check: `GET /health`.

## 6. Other commands

```bash
python -m kopibot export    # bookings.csv + trial_leads.csv in exports/ (for Excel / Google Sheets)
python -m pytest -q         # run the 20 end-to-end conversation tests
```

## How it's built

```
config/centre.yaml          the client's details: the only file you edit per client
kopibot/engine.py           all the logic: menus, booking, trial, reminders (channel-neutral)
kopibot/db.py               SQLite storage (swap for Supabase later for the Kopi Hub dashboard)
kopibot/ai.py               optional AI answers, restricted to the centre's info
kopibot/channels/telegram.py, whatsapp.py   adapters that turn messages into each app's format
kopibot/__main__.py         serve / cli / seed / export
tests/test_flows.py         scripted conversations covering every flow
demo/index.html             clickable browser demo for pitches and Instagram recordings
```

The engine never talks to Telegram or WhatsApp directly: it takes a message in and returns messages out.
That's why the same booking logic works on both, and why adding another channel (e.g. a website chat widget) is a small adapter.

## What's next (roadmap)

- WhatsApp reminder template + automatic fallback
- Google Sheets sync (live timetable the centre can open)
- Kopi Hub: web dashboard on Supabase for the centre to manage tutors, slots and leads
- Fee reminders and PayNow payment links
- Website chat widget (third channel)
