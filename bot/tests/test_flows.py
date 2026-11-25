"""End-to-end conversation tests. Run: python -m pytest -q"""
from __future__ import annotations

import json
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import pytest

from kopibot.config import load_config
from kopibot.db import DB
from kopibot.engine import Engine
from kopibot.messages import Incoming

ROOT = Path(__file__).resolve().parents[1]
SGT = ZoneInfo("Asia/Singapore")
START = datetime(2026, 11, 23, 10, 0, tzinfo=SGT).timestamp()   # Mon 23 Nov 2026, 10:00am


class Sim:
    """Drives the engine like several real people chatting."""

    def __init__(self):
        self.t = START
        self.cfg = load_config(ROOT / "config/centre.yaml")
        self.e = Engine(self.cfg, DB(":memory:"), ai=None, clock=lambda: self.t)

    def say(self, who, text):
        return self.e.handle(Incoming("cli", who, who, text=text))

    def tap(self, who, data):
        return self.e.handle(Incoming("cli", who, who, button=data))

    def advance(self, seconds):
        self.t += seconds
        return self.e.tick()

    @staticmethod
    def to(outs, who):
        return [o.reply for o in outs if o.chat_id == who]

    @staticmethod
    def btn(reply, starts):
        for b in reply.flat_buttons():
            if b.data.startswith(starts):
                return b.data
        raise AssertionError(f"no button {starts!r} in {[b.data for b in reply.flat_buttons()]}")

    # ── shortcuts ────────────────────────────────────────────
    def make_admin(self, who="boss"):
        self.say(who, "/admin ADMIN2027")

    def make_tutor(self, who="tan", tutor_id="t1"):
        self.say(who, "/tutor TUTOR2027")
        self.tap(who, f"tw:{tutor_id}")

    def add_slot(self, who="tan", subj="math", day="20261125", hhmm="1600", dur=60, weeks=1):
        self.tap(who, "t_add")
        self.tap(who, f"tas:{subj}")
        self.tap(who, f"tad:{day}")
        self.tap(who, f"tat:{hhmm}")
        self.tap(who, f"tau:{dur}")
        return self.tap(who, f"tar:{weeks}")

    def book(self, who, subj="math", level="Sec 1-2", student="Ethan", mode="centre", pick=0):
        self.tap(who, "m_book")
        self.tap(who, f"bs:{subj}")
        outs = self.tap(who, f"bl:{self.cfg.levels.index(level)}")
        slot_btns = [b.data for b in self.to(outs, who)[0].flat_buttons() if b.data.startswith("bt:")]
        if not slot_btns:
            return outs
        self.tap(who, slot_btns[pick])
        self.tap(who, f"bm:{mode}")
        self.say(who, student)
        return self.tap(who, "bc:yes")


@pytest.fixture
def sim():
    return Sim()


def test_menu_and_faq(sim):
    r = sim.to(sim.say("p1", "hi"), "p1")[0]
    assert "Bright Minds" in r.text
    labels = [b.data for b in r.flat_buttons()]
    assert {"m_trial", "m_faq", "m_book", "m_mine", "m_staff"} <= set(labels)

    r = sim.to(sim.say("p1", "how much are your fees ah"), "p1")[0]
    assert "$280" in r.text
    r = sim.to(sim.say("p1", "where are you located"), "p1")[0]
    assert "Tampines" in r.text
    r = sim.to(sim.tap("p1", "faq:online"), "p1")[0]
    assert "Zoom" in r.text


def test_typed_number_presses_button(sim):
    sim.say("p1", "menu")                      # first button is "Free trial class"
    r = sim.to(sim.say("p1", "1"), "p1")[0]
    assert "free trial" in r.text.lower()


def test_unknown_question_goes_to_staff_and_admin_replies(sim):
    sim.make_admin()
    r = sim.to(sim.say("p1", "can my son bring his dog"), "p1")[0]
    assert "pass your question" in r.text
    outs = sim.tap("p1", sim.btn(r, "hq:"))
    assert "Sent" in sim.to(outs, "p1")[0].text
    admin_msg = sim.to(outs, "boss")[0].text
    assert "can my son bring his dog" in admin_msg and "/reply cli:p1" in admin_msg

    outs = sim.say("boss", "/reply cli:p1 Sorry, no pets allowed 🙏")
    assert "no pets" in sim.to(outs, "p1")[0].text
    assert "Reply sent" in sim.to(outs, "boss")[0].text


def test_talk_to_staff_button(sim):
    sim.make_admin()
    sim.tap("p1", "m_staff")
    outs = sim.say("p1", "Hi can I change to Saturday classes?")
    assert "Saturday" in sim.to(outs, "boss")[0].text


def test_trial_signup_creates_lead_and_alerts_admin(sim):
    sim.make_admin()
    sim.tap("p1", "m_trial")
    sim.tap("p1", f"tl:{sim.cfg.levels.index('P4-P6')}")
    sim.tap("p1", "ts:sci")
    sim.tap("p1", "tt:2")
    sim.say("p1", "Mrs Lee")
    sim.say("p1", "Jayden")
    r = sim.to(sim.say("p1", "12345"), "p1")[0]
    assert "Singapore number" in r.text                         # bad phone is rejected
    r = sim.to(sim.say("p1", "+65 9123 4567"), "p1")[0]
    assert "Jayden" in r.text and "+65 9123 4567" in r.text
    outs = sim.tap("p1", "tc:yes")
    assert "Thank you, Mrs Lee" in sim.to(outs, "p1")[0].text
    lead = sim.to(outs, "boss")[0]
    assert "New trial lead" in lead.text and "Science" in lead.text
    trials = sim.e.db.trials("new")
    assert len(trials) == 1 and trials[0]["pref_time"] == "Saturday"

    sim.tap("boss", sim.btn(lead, "ac:"))
    assert sim.e.db.trials("new") == []


def test_tutor_unlock_and_add_weekly_slots(sim):
    r = sim.to(sim.say("tan", "/tutor WRONG"), "tan")[0]
    assert "isn't right" in r.text
    sim.make_tutor()
    assert sim.e.db.user_by_key("cli:tan")["role"] == "tutor"

    r = sim.to(sim.add_slot(weeks=4), "tan")[0]
    assert "Added 4" in r.text
    r = sim.to(sim.add_slot(hhmm="1630", weeks=1), "tan")[0]   # overlaps Wed 4pm
    assert "clashes" in r.text and "Added" not in r.text
    r = sim.to(sim.add_slot(day="20261123", hhmm="0900"), "tan")[0]   # 9am today already passed
    assert "already passed" in r.text


def test_parents_cannot_use_tutor_buttons(sim):
    r = sim.to(sim.tap("p1", "t_add"), "p1")[0]
    assert "for tutors" in r.text
    r = sim.to(sim.tap("p1", "a_today"), "p1")[0]
    assert "centre staff" in r.text


def test_booking_notifies_tutor_and_admin(sim):
    sim.make_admin()
    sim.make_tutor()
    sim.add_slot()
    outs = sim.book("p1")
    me = sim.to(outs, "p1")[0].text
    assert "Booked" in me and "Ethan" in me and "Wed 25 Nov, 4:00pm" in me
    assert "New booking" in sim.to(outs, "tan")[0].text
    assert "Ms Tan" in sim.to(outs, "boss")[0].text

    # Slot is gone for the next parent
    outs = sim.book("p2", student="Chloe")
    assert "No open" in sim.to(outs, "p2")[0].text
    # …who can ask tutors to open one
    outs = sim.tap("p2", "rq:1")
    assert "Slot request" in sim.to(outs, "tan")[0].text

    # Remembers the student next time
    sim.add_slot(day="20261126")
    sim.tap("p1", "m_book"); sim.tap("p1", "bs:math")
    outs = sim.tap("p1", f"bl:{sim.cfg.levels.index('Sec 1-2')}")
    sim.tap("p1", sim.btn(sim.to(outs, "p1")[0], "bt:"))
    r = sim.to(sim.tap("p1", "bm:online"), "p1")[0]
    assert "Ethan" in r.text
    sim.tap("p1", "bn:same")
    r = sim.to(sim.tap("p1", "bc:yes"), "p1")[0]
    assert "online" in r.text.lower()


def test_two_parents_racing_for_one_slot(sim):
    sim.make_tutor()
    sim.add_slot()
    for p in ("p1", "p2"):
        sim.tap(p, "m_book"); sim.tap(p, "bs:math")
        outs = sim.tap(p, f"bl:{sim.cfg.levels.index('Sec 1-2')}")
        sim.tap(p, sim.btn(sim.to(outs, p)[0], "bt:"))
        sim.tap(p, "bm:centre")
        sim.say(p, f"Kid {p}")
    assert "Booked" in sim.to(sim.tap("p1", "bc:yes"), "p1")[0].text
    assert "someone booked that slot" in sim.to(sim.tap("p2", "bc:yes"), "p2")[0].text


def test_cancel_and_cutoff(sim):
    sim.make_tutor()
    sim.add_slot(day="20261125")                 # Wed 4pm
    sim.book("p1")
    r = sim.to(sim.tap("p1", "m_mine"), "p1")[0]
    assert "Wed 25 Nov" in r.text
    sim.tap("p1", sim.btn(r, "mc:"))
    outs = sim.tap("p1", sim.btn(sim.to(sim.tap("p1", sim.btn(r, "mc:")), "p1")[0], "mcy:"))
    assert "Cancelled" in sim.to(outs, "p1")[0].text
    assert "Cancelled" in sim.to(outs, "tan")[0].text
    assert sim.e.db.open_slots("math", ["t1"], 0, 2**31)        # slot reopened

    sim.book("p1")
    sim.t = datetime(2026, 11, 25, 9, 0, tzinfo=SGT).timestamp()   # 7h before
    r = sim.to(sim.tap("p1", "m_mine"), "p1")[0]
    r = sim.to(sim.tap("p1", sim.btn(r, "mc:")), "p1")[0]
    assert "less than 24 hours" in r.text


def test_reschedule_moves_the_booking(sim):
    sim.make_admin()
    sim.make_tutor()
    sim.add_slot(day="20261125")
    sim.add_slot(day="20261127", hhmm="1900")
    sim.book("p1", pick=0)
    r = sim.to(sim.tap("p1", "m_mine"), "p1")[0]
    outs = sim.tap("p1", sim.btn(r, "mr:"))
    slots = sim.to(outs, "p1")[-1]
    new = [b.data for b in slots.flat_buttons() if b.data.startswith("bt:")]
    assert len(new) == 1                                       # only Fri left (Wed is theirs)
    sim.tap("p1", new[0]); sim.tap("p1", "bm:centre"); sim.tap("p1", "bn:same")
    outs = sim.tap("p1", "bc:yes")
    assert "Rescheduled" in sim.to(outs, "tan")[0].text
    mine = sim.e.db.user_bookings("cli:p1", 0)
    assert len(mine) == 1 and datetime.fromtimestamp(mine[0]["start_ts"], SGT).day == 27
    assert len(sim.e.db.open_slots("math", ["t1"], 0, 2**31)) == 1   # Wed reopened


def test_reminders_once_each(sim):
    sim.make_tutor()
    sim.add_slot(day="20261125")                                # Wed 4pm
    sim.book("p1")
    lesson = datetime(2026, 11, 25, 16, 0, tzinfo=SGT).timestamp()

    sim.t = lesson - 25 * 3600
    assert sim.e.tick() == []
    sim.t = lesson - 23.5 * 3600
    outs = sim.e.tick()
    assert "Reminder" in sim.to(outs, "p1")[0].text and "tomorrow" in sim.to(outs, "p1")[0].text
    assert "Lesson" in sim.to(outs, "tan")[0].text
    sim.t += 600
    assert sim.e.tick() == []                                   # no duplicates
    sim.t = lesson - 1.5 * 3600
    outs = sim.e.tick()
    assert "in 1h 30min" in sim.to(outs, "p1")[0].text
    sim.t = lesson + 600
    assert sim.e.tick() == []


def test_last_minute_booking_skips_early_reminder(sim):
    sim.make_tutor()
    sim.add_slot(day="20261123", hhmm="1600")                   # today 4pm, 6h away
    sim.book("p1")
    sim.t += 60
    assert not [o for o in sim.e.tick() if "Reminder" in o.reply.text]   # 24h reminder skipped
    sim.t = datetime(2026, 11, 23, 14, 30, tzinfo=SGT).timestamp()
    assert sim.to(sim.e.tick(), "p1")


def test_daily_summary_once_a_day(sim):
    sim.make_admin()
    sim.make_tutor()
    sim.add_slot(day="20261125")
    sim.book("p1")
    sim.t = datetime(2026, 11, 25, 7, 59, tzinfo=SGT).timestamp()
    assert not [o for o in sim.e.tick() if "Good morning" in o.reply.text]
    sim.t += 120
    outs = sim.e.tick()
    assert "Ethan" in sim.to(outs, "boss")[0].text
    assert "1 lesson" in sim.to(outs, "tan")[0].text
    sim.t += 3600
    assert not [o for o in sim.e.tick() if "Good morning" in o.reply.text]


def test_tutor_schedule_and_cancel(sim):
    sim.make_admin()
    sim.make_tutor()
    sim.add_slot(day="20261125")
    sim.add_slot(day="20261126")
    sim.book("p1")
    r = sim.to(sim.tap("tan", "t_sched"), "tan")[0]
    assert "Ethan" in r.text and "open" in r.text

    outs = sim.tap("tan", sim.btn(r, "tx:"))                    # remove the open one
    assert "Removed" in sim.to(outs, "tan")[0].text
    r = sim.to(sim.tap("tan", "t_sched"), "tan")[0]
    outs = sim.tap("tan", sim.btn(sim.to(sim.tap("tan", sim.btn(r, "tcl:")), "tan")[0], "tcly:"))
    assert "can't make" in sim.to(outs, "p1")[0].text
    assert "Tutor cancelled" in sim.to(outs, "boss")[0].text
    assert sim.e.db.user_bookings("cli:p1", 0) == []


def test_admin_views(sim):
    sim.make_admin()
    sim.make_tutor()
    sim.add_slot(day="20261123", hhmm="1600")
    sim.book("p1")
    assert "Ethan" in sim.to(sim.tap("boss", "a_today"), "boss")[0].text
    assert "Ethan" in sim.to(sim.tap("boss", "a_week"), "boss")[0].text
    assert "No new trial" in sim.to(sim.tap("boss", "a_trials"), "boss")[0].text


def test_whatsapp_rendering_and_parsing():
    from kopibot.channels.whatsapp import WhatsAppChannel
    from kopibot.messages import Button, Reply

    two = WhatsAppChannel.build_payloads("6591234567", Reply("Pick", [[Button("Yes", "a"), Button("No", "b")]]))
    assert two[0]["interactive"]["type"] == "button"
    six = WhatsAppChannel.build_payloads("6591234567", Reply("Pick", [[Button(f"Option number {i} long label here", f"x:{i}")] for i in range(6)]))
    rows = six[0]["interactive"]["action"]["sections"][0]["rows"]
    assert six[0]["interactive"]["type"] == "list" and len(rows) == 6 and len(rows[0]["title"]) <= 24
    many = WhatsAppChannel.build_payloads("6591234567", Reply("Day?", [[Button(f"D{i}", f"d:{i}")] for i in range(14)]))
    assert many[0]["type"] == "text" and "14. D13" in many[0]["text"]["body"]

    payload = {"entry": [{"changes": [{"value": {
        "contacts": [{"wa_id": "6591234567", "profile": {"name": "Mrs Lee"}}],
        "messages": [{"from": "6591234567", "type": "text", "text": {"body": "hi"}},
                     {"from": "6591234567", "type": "interactive",
                      "interactive": {"type": "list_reply", "list_reply": {"id": "bs:math", "title": "Math"}}}]}}]}]}
    inc = WhatsAppChannel.parse(payload)
    assert inc[0].text == "hi" and inc[0].name == "Mrs Lee" and inc[1].button == "bs:math"


def test_telegram_adapter_builds():
    from kopibot.channels.telegram import TelegramChannel

    async def noop(_):
        pass
    TelegramChannel("123456:TEST-token", noop)


def test_config_rejects_bad_subject(tmp_path):
    import yaml
    raw = yaml.safe_load((ROOT / "config/centre.yaml").read_text(encoding="utf-8"))
    raw["tutors"][0]["subjects"] = ["physics"]
    p = tmp_path / "bad.yaml"
    p.write_text(yaml.safe_dump(raw), encoding="utf-8")
    with pytest.raises(ValueError, match="physics"):
        load_config(p)


def test_number_only_maps_to_latest_buttons(sim):
    sim.tap("p1", "m_trial")
    sim.tap("p1", "tl:0"); sim.tap("p1", "ts:eng")
    r = sim.to(sim.tap("p1", "tt:0"), "p1")[0]          # "What's your name?" — no buttons
    assert not r.buttons
    r = sim.to(sim.say("p1", "1"), "p1")[0]             # a digit must NOT press an old button
    assert "type your name" in r.text
