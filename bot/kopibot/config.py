"""Loads config/centre.yaml into simple objects."""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from zoneinfo import ZoneInfo

import yaml


@dataclass
class Tutor:
    id: str
    name: str
    subjects: list[str]
    levels: list[str]


@dataclass
class FaqItem:
    id: str
    title: str
    keywords: list[str]
    answer: str


class Config:
    def __init__(self, raw: dict):
        c = raw["centre"]
        self.name: str = c["name"]
        self.short_name: str = c.get("short_name", c["name"])
        self.tz = ZoneInfo(c.get("timezone", "Asia/Singapore"))
        self.address: str = c.get("address", "")
        self.phone: str = c.get("phone", "")
        self.hours: str = c.get("hours", "")
        self.tutor_code: str = str(c["tutor_code"])
        self.admin_code: str = str(c["admin_code"])

        self.levels: list[str] = list(raw["levels"])
        self.subjects: dict[str, str] = dict(raw["subjects"])
        self.tutors: list[Tutor] = [Tutor(**t) for t in raw["tutors"]]

        b = raw.get("booking", {})
        self.slot_times: list[str] = b.get("slot_times", ["16:00", "19:00"])
        self.durations: list[int] = [int(x) for x in b.get("durations_min", [60, 90])]
        self.days_ahead: int = int(b.get("days_ahead", 14))
        self.cancel_cutoff_hours: int = int(b.get("cancel_cutoff_hours", 24))
        self.reminders_hours: list[int] = sorted((int(x) for x in b.get("reminders_hours", [24, 2])), reverse=True)
        self.daily_summary_time: str = b.get("daily_summary_time", "08:00")

        t = raw.get("trial", {})
        self.trial_enabled: bool = bool(t.get("enabled", True))
        self.trial_times: list[str] = t.get("preferred_times", ["Weekday", "Weekend"])

        self.faq: list[FaqItem] = [FaqItem(**f) for f in raw.get("faq", [])]

        ai = raw.get("ai", {})
        self.ai_enabled: bool = bool(ai.get("enabled", False))
        self.ai_model: str = ai.get("model", "claude-haiku-4-5")

        self._validate()

    def _validate(self) -> None:
        for t in self.tutors:
            for s in t.subjects:
                if s not in self.subjects:
                    raise ValueError(f"Tutor {t.name}: unknown subject id '{s}'")
            for lv in t.levels:
                if lv not in self.levels:
                    raise ValueError(f"Tutor {t.name}: unknown level '{lv}'")

    def tutor(self, tutor_id: str) -> Tutor | None:
        return next((t for t in self.tutors if t.id == tutor_id), None)

    def faq_item(self, faq_id: str) -> FaqItem | None:
        return next((f for f in self.faq if f.id == faq_id), None)

    def info_text(self) -> str:
        """Everything the AI is allowed to answer from."""
        parts = [f"Centre: {self.name}", f"Address: {self.address}", f"Phone: {self.phone}",
                 f"Hours: {self.hours}", "Levels: " + ", ".join(self.levels),
                 "Subjects: " + ", ".join(self.subjects.values()),
                 "Tutors: " + "; ".join(f"{t.name} ({', '.join(self.subjects[s] for s in t.subjects)})" for t in self.tutors)]
        parts += [f"{f.title}: {f.answer.strip()}" for f in self.faq]
        return "\n".join(parts)


def load_config(path: str | Path = "config/centre.yaml") -> Config:
    with open(path, encoding="utf-8") as fh:
        return Config(yaml.safe_load(fh))
