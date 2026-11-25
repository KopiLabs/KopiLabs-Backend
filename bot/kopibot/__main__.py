"""Run the bot.

  python -m kopibot serve     # live: Telegram (polling) + WhatsApp webhook + reminders
  python -m kopibot cli       # chat with the bot in your terminal, no tokens needed
  python -m kopibot seed      # add sample tutor slots for the next 7 days (demos)
  python -m kopibot export    # bookings + trial leads to CSV in exports/
"""


import asyncio
import csv
import logging
import os
import sys
import time
from contextlib import asynccontextmanager
from datetime import datetime, timedelta
from pathlib import Path

from .ai import AIHelper
from .config import load_config
from .db import DB
from .engine import Engine
from .messages import Incoming, Outgoing

log = logging.getLogger("kopibot")


def load_env(path: str = ".env") -> None:
    """Tiny .env reader so there's one less dependency."""
    p = Path(path)
    if not p.exists():
        return
    for line in p.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))


def build_engine(db_path: str | None = None, clock=time.time) -> Engine:
    cfg = load_config(os.getenv("KOPIBOT_CONFIG", "config/centre.yaml"))
    db = DB(db_path or os.getenv("KOPIBOT_DB", "data/kopibot.db"))
    ai = AIHelper(cfg.info_text(), cfg.ai_model, cfg.ai_enabled)
    return Engine(cfg, db, ai, clock=clock)


# ════════════════════════════════════════════════════════════════
#  serve — the real thing
# ════════════════════════════════════════════════════════════════
def serve() -> None:
    import uvicorn
    from fastapi import FastAPI, Request, Response

    engine = build_engine()
    channels: dict[str, object] = {}
    lock = asyncio.Lock()   # one message at a time keeps SQLite simple and safe

    async def dispatch(outs: list[Outgoing]) -> None:
        for o in outs:
            ch = channels.get(o.channel)
            if ch is None:
                log.warning("No %s channel running; dropped a message to %s", o.channel, o.chat_id)
                continue
            try:
                await ch.send(o.chat_id, o.reply)
            except Exception:
                log.exception("Send failed to %s:%s", o.channel, o.chat_id)

    async def on_incoming(inc: Incoming) -> None:
        async with lock:
            try:
                outs = engine.handle(inc)
            except Exception:
                log.exception("Engine error")
                outs = engine._out  # the apology message
        await dispatch(outs)

    async def ticker():
        while True:
            try:
                async with lock:
                    outs = engine.tick()
                await dispatch(outs)
            except Exception:
                log.exception("Tick failed")
            await asyncio.sleep(60)

    @asynccontextmanager
    async def lifespan(_app):
        if os.getenv("TELEGRAM_BOT_TOKEN"):
            from .channels.telegram import TelegramChannel
            tg = TelegramChannel(os.environ["TELEGRAM_BOT_TOKEN"], on_incoming)
            channels["telegram"] = tg
            await tg.start()
        if os.getenv("WHATSAPP_TOKEN") and os.getenv("WHATSAPP_PHONE_NUMBER_ID"):
            from .channels.whatsapp import WhatsAppChannel
            channels["whatsapp"] = WhatsAppChannel(os.environ["WHATSAPP_TOKEN"],
                                                   os.environ["WHATSAPP_PHONE_NUMBER_ID"],
                                                   os.getenv("WHATSAPP_VERIFY_TOKEN", "kopilabs"))
        if not channels:
            log.error("No channel configured. Add TELEGRAM_BOT_TOKEN and/or WHATSAPP_* to .env")
        log.info("Running channels: %s | AI answers: %s", ", ".join(channels) or "none",
                 "on" if engine.ai and engine.ai.available else "off")
        task = asyncio.create_task(ticker())
        yield
        task.cancel()
        for ch in channels.values():
            await ch.stop()

    app = FastAPI(title="Kopi Labs Tuition Bot", lifespan=lifespan)

    @app.get("/health")
    async def health():
        return {"ok": True, "channels": list(channels)}

    @app.get("/webhook/whatsapp")
    async def wa_verify(request: Request):
        ch = channels.get("whatsapp")
        q = request.query_params
        challenge = ch.verify(q.get("hub.mode"), q.get("hub.verify_token"), q.get("hub.challenge")) if ch else None
        return Response(challenge, media_type="text/plain") if challenge else Response(status_code=403)

    @app.post("/webhook/whatsapp")
    async def wa_incoming(request: Request):
        from .channels.whatsapp import WhatsAppChannel
        payload = await request.json()
        for inc in WhatsAppChannel.parse(payload):
            asyncio.create_task(on_incoming(inc))   # reply fast; Meta retries slow webhooks
        return {"ok": True}

    uvicorn.run(app, host="0.0.0.0", port=int(os.getenv("PORT", "8000")))


# ════════════════════════════════════════════════════════════════
#  cli — try it in the terminal
# ════════════════════════════════════════════════════════════════
CLI_HELP = """
Kopi Labs bot — terminal simulator
  type normally to chat · type a number to tap a button
  :as NAME     switch to another person (e.g. :as tutor1, :as boss)
  :time +3h    move the clock forward (m/h/d), then reminders run
  :tick        run reminders/summary now
  :quit        exit
Try:  menu  ·  /tutor TUTOR2027  ·  /admin ADMIN2027
"""


def cli() -> None:
    offset = [0]
    engine = build_engine(os.getenv("KOPIBOT_DB", "data/cli-demo.db"), clock=lambda: time.time() + offset[0])
    me = ["parent1"]

    def show(outs):
        for o in outs:
            who = "you" if o.chat_id == me[0] else o.chat_id
            print(f"\n🤖 → {who}:\n{o.reply.text.replace('*', '')}")
            for i, b in enumerate(o.reply.flat_buttons(), 1):
                print(f"   [{i}] {b.label}")

    print(CLI_HELP)
    show(engine.handle(Incoming("cli", me[0], "Mrs Lee", text="menu")))
    while True:
        try:
            line = input(f"\n[{me[0]}] > ").strip()
        except (EOFError, KeyboardInterrupt):
            break
        if line in (":quit", ":q", "exit"):
            break
        if line.startswith(":as "):
            me[0] = line[4:].strip() or "parent1"
            print(f"(now chatting as {me[0]})")
            continue
        if line.startswith(":time"):
            arg = line[5:].strip() or "+1h"
            n, unit = int(arg[1:-1]), arg[-1]
            offset[0] += n * {"m": 60, "h": 3600, "d": 86400}[unit]
            print(f"(clock is now {datetime.fromtimestamp(engine.now(), engine.cfg.tz):%a %d %b %H:%M})")
            show(engine.tick())
            continue
        if line == ":tick":
            show(engine.tick())
            continue
        show(engine.handle(Incoming("cli", me[0], me[0], text=line)))


# ════════════════════════════════════════════════════════════════
#  seed / export
# ════════════════════════════════════════════════════════════════
def seed(db_path: str | None = None) -> int:
    engine = build_engine(db_path)
    cfg, now = engine.cfg, engine.now()
    today = datetime.fromtimestamp(now, cfg.tz).replace(hour=0, minute=0, second=0, microsecond=0)
    added = 0
    for i, t in enumerate(cfg.tutors):
        for d in range(1, 8):
            day = today + timedelta(days=d)
            for hm in cfg.slot_times[i % 3::3]:   # spread tutors over different times
                h, m = (int(x) for x in hm.split(":"))
                ts = int(day.replace(hour=h, minute=m).timestamp())
                subj = t.subjects[(d + i) % len(t.subjects)]
                if engine.db.add_slot(t.id, subj, ts, cfg.durations[0], now):
                    added += 1
    print(f"Added {added} sample slots.")
    return added


def export() -> None:
    engine = build_engine()
    out = Path("exports")
    out.mkdir(exist_ok=True)
    cfg = engine.cfg
    rows = engine.db.bookings_between(0, 2**31 - 1)
    with open(out / "bookings.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        w.writerow(["booking_id", "date_time", "tutor", "subject", "student", "level", "mode"])
        for b in rows:
            w.writerow([b["id"], datetime.fromtimestamp(b["start_ts"], cfg.tz).strftime("%Y-%m-%d %H:%M"),
                        cfg.tutor(b["tutor_id"]).name, cfg.subjects[b["subject"]], b["student"], b["level"], b["mode"]])
    with open(out / "trial_leads.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        w.writerow(["lead_id", "created", "parent", "phone", "student", "level", "subject", "preferred", "status"])
        for t in engine.db.trials():
            w.writerow([t["id"], datetime.fromtimestamp(t["created_at"], cfg.tz).strftime("%Y-%m-%d %H:%M"),
                        t["parent"], t["phone"], t["student"], t["level"],
                        cfg.subjects.get(t["subject"], t["subject"]), t["pref_time"], t["status"]])
    print(f"Wrote {len(rows)} bookings and trial leads to {out}/")


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    load_env()
    cmd = sys.argv[1] if len(sys.argv) > 1 else "serve"
    {"serve": serve, "cli": cli, "seed": seed, "export": export}.get(cmd, lambda: print(__doc__))()


if __name__ == "__main__":
    main()
