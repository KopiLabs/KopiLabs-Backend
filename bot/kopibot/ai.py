"""Optional AI fallback for questions the FAQ keywords don't match.

Only runs when ANTHROPIC_API_KEY is set and `ai.enabled` is true in the config.
The model is told to answer ONLY from the centre's own info and to say
"STAFF" when it doesn't know, so it never makes up fees or policies.
"""
from __future__ import annotations

import os

SYSTEM = """You are the friendly front-desk assistant for a tuition centre in Singapore.
Answer the parent's or student's question using ONLY the centre information below.
Keep it under 80 words, warm and clear. Plain text, no markdown headings.
If the answer is not in the information, or the question needs a human (complaints,
special requests, refunds, a specific child's progress), reply with exactly: STAFF

CENTRE INFORMATION:
{info}
"""


class AIHelper:
    def __init__(self, info_text: str, model: str, enabled: bool):
        self.info = info_text
        self.model = model
        self.client = None
        if enabled and os.getenv("ANTHROPIC_API_KEY"):
            try:
                import anthropic
                self.client = anthropic.Anthropic()
            except Exception:  # library missing or bad key setup: just run without AI
                self.client = None

    @property
    def available(self) -> bool:
        return self.client is not None

    def answer(self, question: str) -> str | None:
        """Returns an answer, or None if it should go to staff (or AI is off/failed)."""
        if not self.client:
            return None
        try:
            msg = self.client.messages.create(
                model=self.model, max_tokens=300,
                system=SYSTEM.format(info=self.info),
                messages=[{"role": "user", "content": question[:1000]}])
            text = "".join(b.text for b in msg.content if getattr(b, "type", "") == "text").strip()
        except Exception:
            return None
        if not text or text.upper().startswith("STAFF"):
            return None
        return text
