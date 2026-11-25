"""The tuition-centre bot brain.

    engine.handle(Incoming) -> [Outgoing, ...]   # every message or button press
    engine.tick()           -> [Outgoing, ...]   # call every minute: reminders + daily summary

Three kinds of people use it:
  • parents / students — FAQ, free trial sign-up, book / reschedule / cancel lessons
  • tutors  (/tutor CODE) — add available slots, see schedule, cancel a lesson
  • admins  (/admin CODE) — today's lessons, the week, trial leads, reply to parents

Button presses come back as short strings like "bs:math" (action:argument).
Anyone can also type the number of a button instead of tapping it, which is
how WhatsApp / terminal users pick from long lists.
"""
from __future__ import annotations

import json
import re
import time
from datetime import datetime, timedelta

from .ai import AIHelper
from .config import Config
from .db import DB
from .messages import Button, Incoming, Outgoing, Reply

MENU_WORDS = {"menu", "start", "/start", "/menu", "hi", "hello", "hey", "home", "back", "/cancel", "cancel all"}
B = Button


class Engine:
    def __init__(self, cfg: Config, db: DB, ai: AIHelper | None = None, clock=time.time):
        self.cfg = cfg
        self.db = db
        self.ai = ai
        self.clock = clock
        self._out: list[Outgoing] = []

    # ════════════════════════════════════════════════════════════
    #  Public API
    # ════════════════════════════════════════════════════════════
    def handle(self, inc: Incoming) -> list[Outgoing]:
        self._out = []
        now = self.now()
        user = self.db.get_user(inc.channel, inc.chat_id, inc.name, now)
        key = user["key"]

        button = inc.button
        text = (inc.text or "").strip()

        # A typed number picks the matching button from the last message we sent them.
        if not button and text.isdigit():
            offered = json.loads(self.db.kv_get(f"btns:{key}") or "[]")
            idx = int(text) - 1
            if 0 <= idx < len(offered):
                button = offered[idx]
                text = ""

        try:
            if button:
                self._on_button(user, button)
            else:
                self._on_text(user, text)
        except Exception:  # never leave a user hanging on a bug
            self.db.set_state(key, None)
            self._say(self.db.user_by_key(key), Reply(
                "Sorry, something went wrong on our side. Let's start again.", self._menu_buttons(user)))
            raise
        finally:
            self._remember_buttons()
        return self._out

    def tick(self, now: float | None = None) -> list[Outgoing]:
        """Sends due reminders and the daily summary. Safe to call as often as you like."""
        self._out = []
        now = int(now if now is not None else self.now())
        self._send_reminders(now)
        self._send_daily_summary(now)
        self._remember_buttons()
        return self._out

    def now(self) -> int:
        return int(self.clock())

    # ════════════════════════════════════════════════════════════
    #  Routing
    # ════════════════════════════════════════════════════════════
    def _on_text(self, user, text: str) -> None:
        key = user["key"]
        low = text.lower()

        if low in MENU_WORDS or not text:
            self.db.set_state(key, None)
            return self._show_menu(self.db.user_by_key(key), greet=True)

        m = re.match(r"^/?(tutor|admin)\s+(\S+)$", text, re.I)
        if m:
            return self._unlock_role(user, m.group(1).lower(), m.group(2))

        m = re.match(r"^/reply\s+(\S+)\s+(.+)$", text, re.S)
        if m and user["role"] == "admin":
            return self._admin_reply(user, m.group(1), m.group(2).strip())

        state = user["state"]
        if state and state in self._TEXT_STATES:
            return self._TEXT_STATES[state](self, user, text)

        if state:  # waiting for a button but they typed something
            item = self._match_faq(text)
            if item:
                return self._say(user, Reply(item.answer.strip(), [[B("Continue where I was", "resume")]]))
            return self._say(user, Reply("Please tap one of the options above, or type *menu* to start over."))

        self._answer_question(user, text)

    def _on_button(self, user, data: str) -> None:
        action, _, arg = data.partition(":")
        handler = self._BUTTONS.get(action)
        if handler is None:
            return self._show_menu(user)
        handler(self, user, arg)

    # ════════════════════════════════════════════════════════════
    #  Menus
    # ════════════════════════════════════════════════════════════
    def _menu_buttons(self, user) -> list[list[Button]]:
        role = user["role"]
        if role == "tutor":
            return [[B("➕ Add available slots", "t_add")], [B("📋 My schedule", "t_sched")],
                    [B("👨‍👩‍👧 Parent menu", "m_parent")]]
        if role == "admin":
            return [[B("📅 Today's lessons", "a_today"), B("🗓 Next 7 days", "a_week")],
                    [B("🎁 Trial leads", "a_trials")], [B("👨‍👩‍👧 Parent menu", "m_parent")]]
        rows = [[B("❓ Questions", "m_faq"), B("📅 Book a lesson", "m_book")],
                [B("🗓 My lessons", "m_mine"), B("💬 Talk to staff", "m_staff")]]
        if self.cfg.trial_enabled:
            rows.insert(0, [B("📝 Free trial class", "m_trial")])
        return rows

    def _show_menu(self, user, greet: bool = False, as_parent: bool = False) -> None:
        name = (user["name"] or "").split(" ")[0]
        role = "parent" if as_parent else user["role"]
        if role == "tutor":
            t = self.cfg.tutor(user["tutor_id"])
            text = f"👋 Hi {t.name if t else name}! Tutor menu:"
        elif role == "admin":
            text = f"🛠 {self.cfg.short_name} admin menu:"
        else:
            hello = f"Hi {name}! " if name and greet else ""
            text = (f"👋 {hello}Welcome to *{self.cfg.name}*.\n"
                    "I can answer questions, book lessons and sort out reschedules — any time.\n"
                    "What would you like to do?") if greet else "What would you like to do?"
        buttons = self._menu_buttons(user) if not as_parent else self._parent_buttons()
        self._say(user, Reply(text, buttons))

    def _parent_buttons(self) -> list[list[Button]]:
        rows = [[B("❓ Questions", "m_faq"), B("📅 Book a lesson", "m_book")],
                [B("🗓 My lessons", "m_mine"), B("💬 Talk to staff", "m_staff")]]
        if self.cfg.trial_enabled:
            rows.insert(0, [B("📝 Free trial class", "m_trial")])
        return rows

    def _btn_menu(self, user, _arg):
        self.db.set_state(user["key"], None)
        self._show_menu(user)

    def _btn_parent(self, user, _arg):
        self.db.set_state(user["key"], None)
        self._show_menu(user, as_parent=True)

    def _btn_resume(self, user, _arg):
        self._say(user, Reply("No problem — please pick from the options above, or type *menu*."))

    # ════════════════════════════════════════════════════════════
    #  FAQ + questions
    # ════════════════════════════════════════════════════════════
    def _btn_faq_menu(self, user, _arg):
        rows = [[B(f.title, f"faq:{f.id}")] for f in self.cfg.faq]
        rows.append([B("⬅️ Menu", "menu")])
        self._say(user, Reply("What would you like to know?", rows))

    def _btn_faq(self, user, faq_id):
        item = self.cfg.faq_item(faq_id)
        if not item:
            return self._btn_faq_menu(user, "")
        self._say(user, Reply(item.answer.strip(),
                              [[B("❓ Another question", "m_faq"), B("⬅️ Menu", "menu")]]))

    def _match_faq(self, text: str):
        low = f" {text.lower()} "
        best, best_score = None, 0
        for f in self.cfg.faq:
            score = sum(1 for kw in f.keywords if re.search(rf"\b{re.escape(kw.lower())}\b", low))
            if score > best_score:
                best, best_score = f, score
        return best

    def _answer_question(self, user, text: str) -> None:
        item = self._match_faq(text)
        if item:
            return self._say(user, Reply(item.answer.strip(),
                                         [[B("❓ More questions", "m_faq"), B("⬅️ Menu", "menu")]]))
        if self.ai and self.ai.available:
            ans = self.ai.answer(text)
            if ans:
                return self._say(user, Reply(ans, [[B("💬 Talk to staff", "m_staff"), B("⬅️ Menu", "menu")]]))
        self._say(user, Reply("I'm not sure about that one. Want me to pass your question to our staff?",
                              [[B("✅ Yes, send to staff", f"hq:{self._stash(user, 'q', text)}")],
                               [B("⬅️ Menu", "menu")]]))

    # ════════════════════════════════════════════════════════════
    #  Talk to staff (handoff)
    # ════════════════════════════════════════════════════════════
    def _btn_staff(self, user, _arg):
        self.db.set_state(user["key"], "handoff")
        self._say(user, Reply("Sure! Type your message and I'll pass it to our staff. 💬",
                              [[B("⬅️ Never mind", "menu")]]))

    def _txt_handoff(self, user, text):
        self.db.set_state(user["key"], None)
        self._forward_to_staff(user, text)

    def _btn_handoff_question(self, user, _arg):
        text = self._unstash(user, "q") or "(question)"
        self._forward_to_staff(user, text)

    def _forward_to_staff(self, user, text):
        who = user["name"] or "A parent"
        for a in self.db.users_with_role("admin"):
            self._say(a, Reply(f"💬 *Message from {who}* ({user['channel']}):\n{text}\n\n"
                               f"Reply with:\n/reply {user['key']} your message"))
        self._say(user, Reply("✅ Sent! Our staff will reply right here, usually within the day.",
                              [[B("⬅️ Menu", "menu")]]))

    def _admin_reply(self, admin, target_key, text):
        target = self.db.user_by_key(target_key)
        if not target:
            return self._say(admin, Reply(f"Couldn't find {target_key}."))
        self._say(target, Reply(f"💬 *{self.cfg.short_name} staff:*\n{text}",
                                [[B("💬 Reply", "m_staff"), B("⬅️ Menu", "menu")]]))
        self._say(admin, Reply("✅ Reply sent."))

    # ════════════════════════════════════════════════════════════
    #  Free trial (lead capture)
    # ════════════════════════════════════════════════════════════
    def _btn_trial(self, user, _arg):
        self.db.set_state(user["key"], "trial", {})
        self._say(user, Reply("🎁 Great! Let's book a *free trial class*.\nWhich level is your child in?",
                              self._grid([B(lv, f"tl:{i}") for i, lv in enumerate(self.cfg.levels)], 2)))

    def _btn_trial_level(self, user, idx):
        data = self._data(user)
        data["level"] = self.cfg.levels[int(idx)]
        self.db.set_state(user["key"], "trial", data)
        subs = self._subjects_for_level(data["level"])
        self._say(user, Reply("Which subject?", self._grid([B(self.cfg.subjects[s], f"ts:{s}") for s in subs], 2)))

    def _btn_trial_subject(self, user, subj):
        data = self._data(user)
        data["subject"] = subj
        self.db.set_state(user["key"], "trial", data)
        self._say(user, Reply("When usually works best?",
                              self._grid([B(t, f"tt:{i}") for i, t in enumerate(self.cfg.trial_times)], 2)))

    def _btn_trial_time(self, user, idx):
        data = self._data(user)
        data["time"] = self.cfg.trial_times[int(idx)]
        self.db.set_state(user["key"], "trial_parent", data)
        self._say(user, Reply("What's *your* name? (parent / guardian)"))

    def _txt_trial_parent(self, user, text):
        if not self._valid_name(text):
            return self._say(user, Reply("Please type your name (e.g. *Mrs Lee*)."))
        data = self._data(user)
        data["parent"] = text.strip()
        self.db.update_user(user["key"], name=text.strip())
        self.db.set_state(user["key"], "trial_student", data)
        self._say(user, Reply("And your child's name?"))

    def _txt_trial_student(self, user, text):
        if not self._valid_name(text):
            return self._say(user, Reply("Please type your child's name."))
        data = self._data(user)
        data["student"] = text.strip()
        self.db.set_state(user["key"], "trial_phone", data)
        self._say(user, Reply("Last one — your mobile number, so we can confirm the slot?"))

    def _txt_trial_phone(self, user, text):
        phone = self._clean_phone(text)
        if not phone:
            return self._say(user, Reply("Please type a Singapore number, e.g. *9123 4567*."))
        data = self._data(user)
        data["phone"] = phone
        self.db.update_user(user["key"], phone=phone)
        self.db.set_state(user["key"], "trial_confirm", data)
        self._say(user, Reply(
            "Please check:\n"
            f"👤 {data['parent']} (parent)\n🧒 {data['student']} · {data['level']}\n"
            f"📚 {self.cfg.subjects[data['subject']]}\n🕑 {data['time']}\n📱 {phone}",
            [[B("✅ Confirm", "tc:yes"), B("✏️ Start over", "m_trial")]]))

    def _btn_trial_confirm(self, user, _arg):
        d = self._data(user)
        if not all(k in d for k in ("parent", "student", "level", "subject", "time", "phone")):
            return self._btn_trial(user, "")
        tid = self.db.add_trial(user["key"], d["parent"], d["student"], d["level"], d["subject"],
                                d["time"], d["phone"], self.now())
        self.db.update_user(user["key"], student=d["student"])
        self.db.set_state(user["key"], None)
        self._say(user, Reply(f"🎉 Thank you, {d['parent']}! Your trial request is in.\n"
                              "Our team will WhatsApp / call you within 1 working day to fix the exact slot.",
                              [[B("❓ Questions", "m_faq"), B("⬅️ Menu", "menu")]]))
        for a in self.db.users_with_role("admin"):
            self._say(a, Reply(f"🎁 *New trial lead #{tid}*\n{d['parent']} · 📱 {d['phone']}\n"
                               f"🧒 {d['student']} · {d['level']} · {self.cfg.subjects[d['subject']]}\n"
                               f"🕑 Prefers: {d['time']}",
                               [[B("✅ Mark contacted", f"ac:{tid}")]]))

    # ════════════════════════════════════════════════════════════
    #  Book a lesson
    # ════════════════════════════════════════════════════════════
    def _btn_book(self, user, _arg):
        subs = [s for s in self.cfg.subjects if self._tutors_for(s)]
        self.db.set_state(user["key"], "book", {})
        self._say(user, Reply("📅 Which subject?",
                              self._grid([B(self.cfg.subjects[s], f"bs:{s}") for s in subs], 2) + [[B("⬅️ Menu", "menu")]]))

    def _btn_book_subject(self, user, subj):
        data = self._data(user)
        data["subject"] = subj
        self.db.set_state(user["key"], "book", data)
        levels = [lv for lv in self.cfg.levels if self._tutors_for(subj, lv)]
        self._say(user, Reply(f"{self.cfg.subjects[subj]} — which level?",
                              self._grid([B(lv, f"bl:{self.cfg.levels.index(lv)}") for lv in levels], 2)))

    def _btn_book_level(self, user, idx):
        data = self._data(user)
        data["level"] = self.cfg.levels[int(idx)]
        self.db.set_state(user["key"], "book", data)
        self._show_slots(user, 0)

    def _show_slots(self, user, offset: int):
        data = self._data(user)
        subj, level = data["subject"], data["level"]
        now = self.now()
        tutors = [t.id for t in self._tutors_for(subj, level)]
        slots = self.db.open_slots(subj, tutors, now + 3600, now + self.cfg.days_ahead * 86400)
        if not slots:
            return self._say(user, Reply(
                f"😕 No open {self.cfg.subjects[subj]} slots for {level} in the next {self.cfg.days_ahead} days.\n"
                "Want me to ask our tutors to open one?",
                [[B("🙋 Yes, request a slot", "rq:1")], [B("⬅️ Menu", "menu")]]))
        page = slots[offset:offset + 8]
        rows = [[B(f"{self._fmt(s['start_ts'])} · {self.cfg.tutor(s['tutor_id']).name}", f"bt:{s['id']}")] for s in page]
        if offset + 8 < len(slots):
            rows.append([B("➡️ Later slots", f"bp:{offset + 8}")])
        rows.append([B("⬅️ Menu", "menu")])
        self._say(user, Reply(f"Open *{self.cfg.subjects[subj]}* slots ({level}):", rows))

    def _btn_book_page(self, user, offset):
        self._show_slots(user, int(offset))

    def _btn_request_slot(self, user, _arg):
        d = self._data(user)
        who = user["name"] or "A parent"
        msg = (f"🙋 *Slot request*: {who} wants {self.cfg.subjects[d['subject']]} ({d['level']}).\n"
               "Add a slot with ➕ Add available slots and they'll be able to book it.")
        for t in self._tutors_for(d["subject"], d["level"]):
            for tu in self.db.tutor_users(t.id):
                self._say(tu, Reply(msg, [[B("➕ Add slots", "t_add")]]))
        for a in self.db.users_with_role("admin"):
            self._say(a, Reply(msg + f"\nReply with: /reply {user['key']} …"))
        self.db.set_state(user["key"], None)
        self._say(user, Reply("👍 Done — I've asked our tutors. We'll message you here when a slot opens.",
                              [[B("⬅️ Menu", "menu")]]))

    def _btn_book_slot(self, user, slot_id):
        slot = self.db.slot(int(slot_id))
        if not slot or slot["status"] != "open":
            self._say(user, Reply("Sorry, that slot was just taken. Here's what's still open:"))
            return self._show_slots(user, 0)
        data = self._data(user)
        data["slot"] = slot["id"]
        self.db.set_state(user["key"], "book", data)
        self._say(user, Reply("In the centre or online?",
                              [[B("🏫 At the centre", "bm:centre"), B("💻 Online (Zoom)", "bm:online")]]))

    def _btn_book_mode(self, user, mode):
        data = self._data(user)
        data["mode"] = mode
        self.db.set_state(user["key"], "book_student", data)
        if user["student"]:
            return self._say(user, Reply(f"Is this lesson for *{user['student']}*? (Or type another name.)",
                                         [[B(f"✅ Yes, {user['student']}", "bn:same")]]))
        self._say(user, Reply("What's the student's name?"))

    def _txt_book_student(self, user, text):
        if not self._valid_name(text):
            return self._say(user, Reply("Please type the student's name."))
        self._confirm_booking(user, text.strip())

    def _btn_book_same_student(self, user, _arg):
        self._confirm_booking(user, user["student"])

    def _confirm_booking(self, user, student):
        data = self._data(user)
        data["student"] = student
        self.db.set_state(user["key"], "book_confirm", data)
        slot = self.db.slot(data["slot"])
        t = self.cfg.tutor(slot["tutor_id"])
        extra = "\n🔁 This replaces your earlier lesson." if data.get("resched") else ""
        self._say(user, Reply(
            f"Please confirm:\n📚 {self.cfg.subjects[slot['subject']]} · {data['level']}\n"
            f"🗓 {self._fmt(slot['start_ts'])} ({slot['duration']} min)\n👩‍🏫 {t.name}\n"
            f"📍 {'Online (Zoom)' if data['mode'] == 'online' else 'At the centre'}\n🧒 {student}{extra}",
            [[B("✅ Confirm booking", "bc:yes"), B("✖️ Cancel", "menu")]]))

    def _btn_book_confirm(self, user, _arg):
        data = self._data(user)
        if not all(k in data for k in ("slot", "level", "mode", "student")):
            return self._btn_book(user, "")
        now = self.now()
        bid = self.db.book_slot(data["slot"], user["key"], data["student"], data["level"], data["mode"], now)
        if bid is None:
            self._say(user, Reply("Oh no — someone booked that slot a moment ago. Please pick another:"))
            return self._show_slots(user, 0)
        b = self.db.booking(bid)
        # Lessons booked close to start time don't need the earlier reminders.
        for h in self.cfg.reminders_hours:
            if b["start_ts"] - now <= h * 3600:
                self.db.mark_reminded(bid, h)
        self.db.update_user(user["key"], student=data["student"])

        old = None
        if data.get("resched"):
            old = self.db.booking(int(data["resched"]))
            if old and old["status"] == "confirmed" and old["user_key"] == user["key"]:
                self.db.cancel_booking(old["id"])
            else:
                old = None
        self.db.set_state(user["key"], None)

        t = self.cfg.tutor(b["tutor_id"])
        where = "online (Zoom link will be sent before class)" if b["mode"] == "online" else f"at {self.cfg.address}"
        self._say(user, Reply(
            f"✅ *Booked!* {b['student']} · {self.cfg.subjects[b['subject']]} with {t.name}\n"
            f"🗓 {self._fmt(b['start_ts'])}, {where}.\n"
            f"I'll remind you {self._hours_text()} before. Need changes? Use 🗓 My lessons.",
            [[B("🗓 My lessons", "m_mine"), B("⬅️ Menu", "menu")]]))

        verb = "🔁 *Rescheduled*" if old else "🆕 *New booking*"
        moved = f"\n(was {self._fmt(old['start_ts'])})" if old else ""
        note = (f"{verb}: {b['student']} ({b['level']}) · {self.cfg.subjects[b['subject']]}\n"
                f"🗓 {self._fmt(b['start_ts'])} · {'Online' if b['mode'] == 'online' else 'Centre'}{moved}")
        for tu in self.db.tutor_users(b["tutor_id"]):
            self._say(tu, Reply(note))
        if old and old["tutor_id"] != b["tutor_id"]:
            for tu in self.db.tutor_users(old["tutor_id"]):
                self._say(tu, Reply(f"❌ Lesson moved away: {old['student']} on {self._fmt(old['start_ts'])}. "
                                    "That slot is open again."))
        for a in self.db.users_with_role("admin"):
            self._say(a, Reply(note + f"\n👩‍🏫 {t.name}"))

    # ════════════════════════════════════════════════════════════
    #  My lessons (cancel / reschedule)
    # ════════════════════════════════════════════════════════════
    def _btn_mine(self, user, _arg):
        self.db.set_state(user["key"], None)
        bookings = self.db.user_bookings(user["key"], self.now())
        if not bookings:
            return self._say(user, Reply("You have no upcoming lessons.",
                                         [[B("📅 Book a lesson", "m_book"), B("⬅️ Menu", "menu")]]))
        lines, rows = ["🗓 *Your upcoming lessons:*"], []
        for i, b in enumerate(bookings[:8], 1):
            t = self.cfg.tutor(b["tutor_id"])
            lines.append(f"{i}. {self._fmt(b['start_ts'])} — {b['student']}, "
                         f"{self.cfg.subjects[b['subject']]} with {t.name}")
            rows.append([B(f"🔁 Move #{i}", f"mr:{b['id']}"), B(f"❌ Cancel #{i}", f"mc:{b['id']}")])
        rows.append([B("⬅️ Menu", "menu")])
        self._say(user, Reply("\n".join(lines), rows))

    def _own_booking(self, user, booking_id):
        b = self.db.booking(int(booking_id))
        if not b or b["user_key"] != user["key"] or b["status"] != "confirmed":
            return None
        return b

    def _too_late(self, b) -> bool:
        return b["start_ts"] - self.now() < self.cfg.cancel_cutoff_hours * 3600

    def _late_reply(self, user):
        self._say(user, Reply(
            f"This lesson is less than {self.cfg.cancel_cutoff_hours} hours away, so I can't change it here. "
            "Please message our staff and we'll sort it out (e.g. a make-up lesson).",
            [[B("💬 Talk to staff", "m_staff"), B("⬅️ Menu", "menu")]]))

    def _btn_mine_cancel(self, user, booking_id):
        b = self._own_booking(user, booking_id)
        if not b:
            return self._btn_mine(user, "")
        if self._too_late(b):
            return self._late_reply(user)
        self._say(user, Reply(f"Cancel {b['student']}'s {self.cfg.subjects[b['subject']]} lesson on "
                              f"{self._fmt(b['start_ts'])}?",
                              [[B("Yes, cancel it", f"mcy:{b['id']}"), B("No, keep it", "m_mine")]]))

    def _btn_mine_cancel_yes(self, user, booking_id):
        b = self._own_booking(user, booking_id)
        if not b:
            return self._btn_mine(user, "")
        if self._too_late(b):
            return self._late_reply(user)
        self.db.cancel_booking(b["id"])
        self._say(user, Reply("✅ Cancelled. Hope to see you soon!",
                              [[B("📅 Book another", "m_book"), B("⬅️ Menu", "menu")]]))
        note = (f"❌ *Cancelled*: {b['student']} · {self.cfg.subjects[b['subject']]} on "
                f"{self._fmt(b['start_ts'])}. The slot is open again.")
        for tu in self.db.tutor_users(b["tutor_id"]):
            self._say(tu, Reply(note))
        for a in self.db.users_with_role("admin"):
            self._say(a, Reply(note))

    def _btn_mine_resched(self, user, booking_id):
        b = self._own_booking(user, booking_id)
        if not b:
            return self._btn_mine(user, "")
        if self._too_late(b):
            return self._late_reply(user)
        self.db.set_state(user["key"], "book", {"subject": b["subject"], "level": b["level"], "resched": b["id"]})
        self._say(user, Reply(f"🔁 Let's find a new time for {b['student']}. "
                              "Your current lesson stays until you confirm the new one."))
        self._show_slots(self.db.user_by_key(user["key"]), 0)

    # ════════════════════════════════════════════════════════════
    #  Unlocking tutor / admin
    # ════════════════════════════════════════════════════════════
    def _unlock_role(self, user, role, code):
        expected = self.cfg.tutor_code if role == "tutor" else self.cfg.admin_code
        if code != expected:
            return self._say(user, Reply("That code isn't right. Please check with the centre."))
        if role == "admin":
            self.db.update_user(user["key"], role="admin", tutor_id=None, state=None)
            self._say(user, Reply("🛠 You're now an *admin*. You'll get new bookings, trial leads and messages here."))
            return self._show_menu(self.db.user_by_key(user["key"]))
        self._say(user, Reply("Which tutor are you?",
                              [[B(t.name, f"tw:{t.id}")] for t in self.cfg.tutors]))

    def _btn_tutor_who(self, user, tutor_id):
        t = self.cfg.tutor(tutor_id)
        if not t:
            return
        self.db.update_user(user["key"], role="tutor", tutor_id=t.id, name=user["name"] or t.name, state=None)
        self._say(user, Reply(f"✅ Linked as *{t.name}*. You'll get your bookings, changes and reminders here."))
        self._show_menu(self.db.user_by_key(user["key"]))

    # ════════════════════════════════════════════════════════════
    #  Tutor: add slots
    # ════════════════════════════════════════════════════════════
    def _require_tutor(self, user):
        if user["role"] != "tutor":
            self._say(user, Reply("This is for tutors. Type */tutor CODE* to link your account."))
            return None
        return self.cfg.tutor(user["tutor_id"])

    def _btn_t_add(self, user, _arg):
        t = self._require_tutor(user)
        if not t:
            return
        if len(t.subjects) == 1:
            return self._btn_t_subject(user, t.subjects[0], fresh=True)
        self.db.set_state(user["key"], "t_add", {})
        self._say(user, Reply("➕ Which subject is this slot for?",
                              self._grid([B(self.cfg.subjects[s], f"tas:{s}") for s in t.subjects], 2)))

    def _btn_t_subject(self, user, subj, fresh=False):
        data = {} if fresh else self._data(user)
        data["subject"] = subj
        self.db.set_state(user["key"], "t_add", data)
        today = datetime.fromtimestamp(self.now(), self.cfg.tz).date()
        days = [today + timedelta(days=i) for i in range(self.cfg.days_ahead)]
        self._say(user, Reply("Which day?",
                              self._grid([B(self._fmt_day(d), f"tad:{d:%Y%m%d}") for d in days], 2)))

    def _btn_t_day(self, user, day):
        data = self._data(user)
        data["day"] = day
        self.db.set_state(user["key"], "t_add", data)
        self._say(user, Reply("Start time?",
                              self._grid([B(self._fmt_hm(t), f"tat:{t.replace(':', '')}") for t in self.cfg.slot_times], 3)))

    def _btn_t_time(self, user, hhmm):
        data = self._data(user)
        data["time"] = hhmm
        self.db.set_state(user["key"], "t_add", data)
        self._say(user, Reply("How long?", [[B(f"{m} min", f"tau:{m}") for m in self.cfg.durations]]))

    def _btn_t_duration(self, user, minutes):
        data = self._data(user)
        data["duration"] = int(minutes)
        self.db.set_state(user["key"], "t_add", data)
        self._say(user, Reply("Repeat it every week?",
                              [[B("Just once", "tar:1"), B("Weekly × 4", "tar:4")], [B("Weekly × 8", "tar:8")]]))

    def _btn_t_repeat(self, user, weeks):
        t = self._require_tutor(user)
        data = self._data(user)
        if not t or not all(k in data for k in ("subject", "day", "time", "duration")):
            return self._btn_t_add(user, "")
        first = datetime.strptime(data["day"] + data["time"], "%Y%m%d%H%M").replace(tzinfo=self.cfg.tz)
        added, clashes, past = [], [], 0
        now = self.now()
        for w in range(int(weeks)):
            ts = int((first + timedelta(weeks=w)).timestamp())
            if ts <= now:
                past += 1
                continue
            sid = self.db.add_slot(t.id, data["subject"], ts, data["duration"], now)
            (added if sid else clashes).append(ts)
        self.db.set_state(user["key"], None)
        lines = []
        if added:
            lines.append(f"✅ Added {len(added)} {self.cfg.subjects[data['subject']]} slot(s), {data['duration']} min:")
            lines += [f"• {self._fmt(ts)}" for ts in added]
        if clashes:
            lines.append("⚠️ Skipped (clashes with a slot you already have): " + ", ".join(self._fmt(ts) for ts in clashes))
        if past:
            lines.append("⚠️ Skipped a time that has already passed.")
        if added:
            lines.append("Students can book these right away.")
        self._say(user, Reply("\n".join(lines) or "Nothing added.",
                              [[B("➕ Add another", "t_add"), B("📋 My schedule", "t_sched")]]))

    # ════════════════════════════════════════════════════════════
    #  Tutor: schedule
    # ════════════════════════════════════════════════════════════
    def _btn_t_sched(self, user, _arg):
        t = self._require_tutor(user)
        if not t:
            return
        now = self.now()
        slots = self.db.tutor_slots(t.id, now, now + 7 * 86400)
        if not slots:
            return self._say(user, Reply("📋 Nothing in the next 7 days yet.",
                                         [[B("➕ Add available slots", "t_add")]]))
        lines, rows = ["📋 *Your next 7 days:*"], []
        for s in slots:
            if s["status"] == "booked":
                b = self.db.booking_for_slot(s["id"])
                who = f"{b['student']} ({b['level']}, {'online' if b['mode'] == 'online' else 'centre'})" if b else "booked"
                lines.append(f"🟢 {self._fmt(s['start_ts'])} · {self.cfg.subjects[s['subject']]} — {who}")
                if b and len(rows) < 9:
                    rows.append([B(f"❌ Cancel {self._fmt_short(s['start_ts'])}", f"tcl:{b['id']}")])
            else:
                lines.append(f"⚪ {self._fmt(s['start_ts'])} · {self.cfg.subjects[s['subject']]} — open")
                if len(rows) < 9:
                    rows.append([B(f"🗑 Remove {self._fmt_short(s['start_ts'])}", f"tx:{s['id']}")])
        rows.append([B("➕ Add slots", "t_add"), B("⬅️ Menu", "menu")])
        self._say(user, Reply("\n".join(lines), rows))

    def _btn_t_remove(self, user, slot_id):
        t = self._require_tutor(user)
        s = self.db.slot(int(slot_id))
        if not t or not s or s["tutor_id"] != t.id:
            return
        if s["status"] != "open":
            self._say(user, Reply("That slot has been booked — use ❌ Cancel instead."))
        else:
            self.db.set_slot_status(s["id"], "removed")
            self._say(user, Reply(f"🗑 Removed {self._fmt(s['start_ts'])}."))
        self._btn_t_sched(user, "")

    def _btn_t_cancel(self, user, booking_id):
        t = self._require_tutor(user)
        b = self.db.booking(int(booking_id))
        if not t or not b or b["tutor_id"] != t.id or b["status"] != "confirmed":
            return
        self._say(user, Reply(f"Cancel {b['student']}'s lesson on {self._fmt(b['start_ts'])}? "
                              "I'll tell the parent and ask them to rebook.",
                              [[B("Yes, cancel", f"tcly:{b['id']}"), B("No", "t_sched")]]))

    def _btn_t_cancel_yes(self, user, booking_id):
        t = self._require_tutor(user)
        b = self.db.booking(int(booking_id))
        if not t or not b or b["tutor_id"] != t.id or b["status"] != "confirmed":
            return
        self.db.cancel_booking(b["id"], reopen_slot=False)
        parent = self.db.user_by_key(b["user_key"])
        if parent:
            self._say(parent, Reply(
                f"😔 Sorry — {t.name} can't make {b['student']}'s {self.cfg.subjects[b['subject']]} lesson on "
                f"{self._fmt(b['start_ts'])}. Please pick a new time:",
                [[B("📅 Rebook now", "m_book"), B("💬 Talk to staff", "m_staff")]]))
        for a in self.db.users_with_role("admin"):
            self._say(a, Reply(f"⚠️ *Tutor cancelled*: {t.name} · {b['student']} on {self._fmt(b['start_ts'])}. "
                               "Parent has been asked to rebook."))
        self._say(user, Reply("✅ Cancelled and the parent has been told."))
        self._btn_t_sched(user, "")

    # ════════════════════════════════════════════════════════════
    #  Admin
    # ════════════════════════════════════════════════════════════
    def _require_admin(self, user) -> bool:
        if user["role"] != "admin":
            self._say(user, Reply("This is for centre staff. Type */admin CODE* to unlock."))
            return False
        return True

    def _schedule_text(self, start, end, title):
        bookings = self.db.bookings_between(start, end)
        if not bookings:
            return f"{title}\nNo lessons booked."
        lines = [title]
        for b in bookings:
            t = self.cfg.tutor(b["tutor_id"])
            lines.append(f"• {self._fmt(b['start_ts'])} · {t.name} · {b['student']} ({b['level']}) · "
                         f"{self.cfg.subjects[b['subject']]}{' · online' if b['mode'] == 'online' else ''}")
        return "\n".join(lines)

    def _btn_a_today(self, user, _arg):
        if not self._require_admin(user):
            return
        start, end = self._day_bounds(self.now())
        self._say(user, Reply(self._schedule_text(start, end, "📅 *Today's lessons:*"),
                              [[B("🗓 Next 7 days", "a_week"), B("⬅️ Menu", "menu")]]))

    def _btn_a_week(self, user, _arg):
        if not self._require_admin(user):
            return
        now = self.now()
        self._say(user, Reply(self._schedule_text(now, now + 7 * 86400, "🗓 *Next 7 days:*"),
                              [[B("📅 Today", "a_today"), B("⬅️ Menu", "menu")]]))

    def _btn_a_trials(self, user, _arg):
        if not self._require_admin(user):
            return
        leads = self.db.trials("new")
        if not leads:
            return self._say(user, Reply("🎁 No new trial leads. 🎉", [[B("⬅️ Menu", "menu")]]))
        lines, rows = ["🎁 *New trial leads:*"], []
        for t in leads[:8]:
            lines.append(f"#{t['id']} {t['parent']} · 📱 {t['phone']} · {t['student']} ({t['level']}, "
                         f"{self.cfg.subjects.get(t['subject'], t['subject'])}) · {t['pref_time']}")
            rows.append([B(f"✅ Contacted #{t['id']}", f"ac:{t['id']}")])
        rows.append([B("⬅️ Menu", "menu")])
        self._say(user, Reply("\n".join(lines), rows))

    def _btn_a_contacted(self, user, trial_id):
        if not self._require_admin(user):
            return
        self.db.set_trial_status(int(trial_id), "contacted")
        self._say(user, Reply(f"✅ Lead #{trial_id} marked as contacted."))

    # ════════════════════════════════════════════════════════════
    #  Reminders + daily summary
    # ════════════════════════════════════════════════════════════
    def _send_reminders(self, now: int) -> None:
        if not self.cfg.reminders_hours:
            return
        horizon = max(self.cfg.reminders_hours) * 3600
        for b in self.db.bookings_between(now, now + horizon):
            sent = set(json.loads(b["reminded"]))
            left = b["start_ts"] - now
            due = [h for h in self.cfg.reminders_hours if left <= h * 3600 and h not in sent]
            if not due:
                continue
            for h in due:
                self.db.mark_reminded(b["id"], h)
            t = self.cfg.tutor(b["tutor_id"])
            when = self._fmt(b["start_ts"])
            soon = self._left_text(left)
            where = "Online (Zoom)" if b["mode"] == "online" else self.cfg.address
            parent = self.db.user_by_key(b["user_key"])
            if parent:
                self._say(parent, Reply(
                    f"⏰ *Reminder:* {b['student']}'s {self.cfg.subjects[b['subject']]} lesson with {t.name} "
                    f"is {soon} — {when}.\n📍 {where}",
                    [[B("🗓 My lessons", "m_mine")]]))
            for tu in self.db.tutor_users(b["tutor_id"]):
                self._say(tu, Reply(f"⏰ Lesson {soon}: {b['student']} ({b['level']}) · "
                                    f"{self.cfg.subjects[b['subject']]} · {when} · "
                                    f"{'online' if b['mode'] == 'online' else 'centre'}"))

    def _send_daily_summary(self, now: int) -> None:
        local = datetime.fromtimestamp(now, self.cfg.tz)
        if local.strftime("%H:%M") < self.cfg.daily_summary_time:
            return
        today = local.strftime("%Y-%m-%d")
        if self.db.kv_get("last_summary") == today:
            return
        self.db.kv_set("last_summary", today)
        start, end = self._day_bounds(now)
        title = f"☀️ *Good morning! {self._fmt_day(local.date())} schedule:*"
        for a in self.db.users_with_role("admin"):
            leads = len(self.db.trials("new"))
            extra = f"\n\n🎁 {leads} trial lead(s) waiting for a call." if leads else ""
            self._say(a, Reply(self._schedule_text(start, end, title) + extra))
        for t in self.cfg.tutors:
            mine = self.db.bookings_between(start, end, t.id)
            if not mine:
                continue
            lines = [f"☀️ Morning {t.name}! Today you have {len(mine)} lesson(s):"]
            lines += [f"• {self._fmt_hm(datetime.fromtimestamp(b['start_ts'], self.cfg.tz).strftime('%H:%M'))} "
                      f"{b['student']} ({b['level']}) · {self.cfg.subjects[b['subject']]}"
                      f"{' · online' if b['mode'] == 'online' else ''}" for b in mine]
            for tu in self.db.tutor_users(t.id):
                self._say(tu, Reply("\n".join(lines)))

    # ════════════════════════════════════════════════════════════
    #  Helpers
    # ════════════════════════════════════════════════════════════
    def _say(self, user, reply: Reply) -> None:
        self._out.append(Outgoing(user["channel"], user["chat_id"], reply))

    def _remember_buttons(self) -> None:
        """Lets people type a number instead of tapping (WhatsApp lists, terminal)."""
        last: dict[str, list[str]] = {}
        for o in self._out:   # the LAST message each person got decides what a number means
            last[f"{o.channel}:{o.chat_id}"] = [b.data for b in o.reply.flat_buttons()]
        for key, data in last.items():
            self.db.kv_set(f"btns:{key}", json.dumps(data))

    def _data(self, user) -> dict:
        fresh = self.db.user_by_key(user["key"])
        return json.loads(fresh["state_data"] or "{}")

    def _stash(self, user, name, value) -> str:
        data = self._data(user)
        data[name] = value
        self.db.update_user(user["key"], state_data=json.dumps(data))
        return name

    def _unstash(self, user, name):
        return self._data(user).get(name)

    def _tutors_for(self, subject, level=None):
        return [t for t in self.cfg.tutors if subject in t.subjects and (level is None or level in t.levels)]

    def _subjects_for_level(self, level):
        return [s for s in self.cfg.subjects if self._tutors_for(s, level)] or list(self.cfg.subjects)

    @staticmethod
    def _grid(buttons: list[Button], per_row: int) -> list[list[Button]]:
        return [buttons[i:i + per_row] for i in range(0, len(buttons), per_row)]

    @staticmethod
    def _valid_name(text: str) -> bool:
        t = text.strip()
        return 2 <= len(t) <= 60 and not t.isdigit()

    @staticmethod
    def _clean_phone(text: str) -> str | None:
        digits = re.sub(r"[^\d]", "", text)
        if digits.startswith("65") and len(digits) == 10:
            digits = digits[2:]
        if len(digits) == 8 and digits[0] in "3689":
            return f"+65 {digits[:4]} {digits[4:]}"
        return None

    def _day_bounds(self, ts: int) -> tuple[int, int]:
        d = datetime.fromtimestamp(ts, self.cfg.tz).replace(hour=0, minute=0, second=0, microsecond=0)
        return int(d.timestamp()), int((d + timedelta(days=1)).timestamp()) - 1

    def _fmt(self, ts: int) -> str:
        dt = datetime.fromtimestamp(ts, self.cfg.tz)
        return f"{dt:%a} {dt.day} {dt:%b}, {self._fmt_hm(dt.strftime('%H:%M'))}"

    def _fmt_short(self, ts: int) -> str:
        dt = datetime.fromtimestamp(ts, self.cfg.tz)
        return f"{dt:%a} {dt.day}/{dt.month} {self._fmt_hm(dt.strftime('%H:%M'))}"

    @staticmethod
    def _fmt_day(d) -> str:
        return f"{d:%a} {d.day} {d:%b}"

    @staticmethod
    def _fmt_hm(hm: str) -> str:
        h, m = (int(x) for x in hm.split(":"))
        suffix = "am" if h < 12 else "pm"
        return f"{(h % 12) or 12}:{m:02d}{suffix}"

    @staticmethod
    def _left_text(seconds: int) -> str:
        mins = max(1, round(seconds / 60))
        if mins < 60:
            return f"in {mins} min"
        hours, rem = divmod(mins, 60)
        if 18 <= hours <= 30:
            return "tomorrow"
        if hours >= 6 or rem < 10:
            return f"in {hours + (rem >= 30) if hours >= 6 else hours} hour{'s' if hours > 1 else ''}"
        return f"in {hours}h {rem}min"

    def _hours_text(self) -> str:
        hs = self.cfg.reminders_hours
        return " and ".join(f"{h}h" for h in hs) if hs else "shortly"

    # Button prefix → handler
    _BUTTONS = {
        "menu": _btn_menu, "m_parent": _btn_parent, "resume": _btn_resume,
        "m_faq": _btn_faq_menu, "faq": _btn_faq,
        "m_staff": _btn_staff, "hq": _btn_handoff_question,
        "m_trial": _btn_trial, "tl": _btn_trial_level, "ts": _btn_trial_subject, "tt": _btn_trial_time,
        "tc": _btn_trial_confirm,
        "m_book": _btn_book, "bs": _btn_book_subject, "bl": _btn_book_level, "bp": _btn_book_page,
        "bt": _btn_book_slot, "bm": _btn_book_mode, "bn": _btn_book_same_student, "bc": _btn_book_confirm,
        "rq": _btn_request_slot,
        "m_mine": _btn_mine, "mc": _btn_mine_cancel, "mcy": _btn_mine_cancel_yes, "mr": _btn_mine_resched,
        "tw": _btn_tutor_who,
        "t_add": _btn_t_add, "tas": _btn_t_subject, "tad": _btn_t_day, "tat": _btn_t_time,
        "tau": _btn_t_duration, "tar": _btn_t_repeat,
        "t_sched": _btn_t_sched, "tx": _btn_t_remove, "tcl": _btn_t_cancel, "tcly": _btn_t_cancel_yes,
        "a_today": _btn_a_today, "a_week": _btn_a_week, "a_trials": _btn_a_trials, "ac": _btn_a_contacted,
    }

    # States where we expect typed text → handler
    _TEXT_STATES = {
        "handoff": _txt_handoff,
        "trial_parent": _txt_trial_parent, "trial_student": _txt_trial_student, "trial_phone": _txt_trial_phone,
        "book_student": _txt_book_student,
    }
