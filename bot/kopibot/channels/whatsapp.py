"""WhatsApp Cloud API adapter (Meta). Same engine as Telegram.

Needs, in .env:
  WHATSAPP_TOKEN            permanent access token from Meta Business
  WHATSAPP_PHONE_NUMBER_ID  the number's ID (not the phone number itself)
  WHATSAPP_VERIFY_TOKEN     any secret word; you type the same word in Meta's webhook setup

How buttons are shown on WhatsApp:
  1–3 short options  → reply buttons
  4–10 options       → a list ("Choose" menu)
  more than 10       → numbered text; people reply with the number
"""
from __future__ import annotations

import logging

import httpx

from ..messages import Incoming, Reply

log = logging.getLogger(__name__)
GRAPH = "https://graph.facebook.com/v21.0"


def _cut(s: str, n: int) -> str:
    return s if len(s) <= n else s[: n - 1] + "…"


class WhatsAppChannel:
    name = "whatsapp"

    def __init__(self, token: str, phone_number_id: str, verify_token: str):
        self.token = token
        self.phone_id = phone_number_id
        self.verify_token = verify_token
        self.http = httpx.AsyncClient(timeout=15)

    # ── incoming ─────────────────────────────────────────────
    def verify(self, mode: str | None, token: str | None, challenge: str | None) -> str | None:
        """Meta's one-time webhook check. Returns the challenge if the token matches."""
        if mode == "subscribe" and token == self.verify_token:
            return challenge
        return None

    @staticmethod
    def parse(payload: dict) -> list[Incoming]:
        out: list[Incoming] = []
        for entry in payload.get("entry", []):
            for change in entry.get("changes", []):
                value = change.get("value", {})
                names = {c.get("wa_id"): c.get("profile", {}).get("name", "") for c in value.get("contacts", [])}
                for m in value.get("messages", []):
                    frm = m.get("from")
                    name = names.get(frm, "")
                    kind = m.get("type")
                    if kind == "text":
                        out.append(Incoming("whatsapp", frm, name, text=m["text"]["body"]))
                    elif kind == "interactive":
                        it = m["interactive"]
                        picked = it.get("button_reply") or it.get("list_reply") or {}
                        if picked.get("id"):
                            out.append(Incoming("whatsapp", frm, name, button=picked["id"]))
                    elif kind == "button":  # tapped a template quick-reply
                        out.append(Incoming("whatsapp", frm, name, text=m["button"].get("text", "")))
        return out

    # ── outgoing ─────────────────────────────────────────────
    @staticmethod
    def build_payloads(to: str, reply: Reply) -> list[dict]:
        """Turns a Reply into 1–2 WhatsApp API message bodies."""
        buttons = reply.flat_buttons()
        base = {"messaging_product": "whatsapp", "to": to}
        if not buttons:
            return [{**base, "type": "text", "text": {"body": reply.text[:4096]}}]

        body = reply.text
        pre: list[dict] = []
        if len(body) > 1024:  # interactive bodies are capped; send the long text first
            pre = [{**base, "type": "text", "text": {"body": body[:4096]}}]
            body = "Choose an option:"

        if len(buttons) <= 3 and all(len(b.label) <= 20 for b in buttons):
            return pre + [{**base, "type": "interactive", "interactive": {
                "type": "button", "body": {"text": body},
                "action": {"buttons": [{"type": "reply", "reply": {"id": b.data[:256], "title": b.label}}
                                       for b in buttons]}}}]
        if len(buttons) <= 10:
            rows = []
            for b in buttons:
                row = {"id": b.data[:200], "title": _cut(b.label, 24)}
                if len(b.label) > 24:
                    row["description"] = _cut(b.label, 72)
                rows.append(row)
            return pre + [{**base, "type": "interactive", "interactive": {
                "type": "list", "body": {"text": body},
                "action": {"button": "Choose", "sections": [{"title": "Options", "rows": rows}]}}}]
        numbered = "\n".join(f"{i}. {b.label}" for i, b in enumerate(buttons, 1))
        text = f"{reply.text}\n\n{numbered}\n\nReply with a number."
        return [{**base, "type": "text", "text": {"body": text[:4096]}}]

    async def send(self, chat_id: str, reply: Reply) -> None:
        url = f"{GRAPH}/{self.phone_id}/messages"
        headers = {"Authorization": f"Bearer {self.token}"}
        for p in self.build_payloads(chat_id, reply):
            r = await self.http.post(url, json=p, headers=headers)
            if r.status_code >= 400:
                # Common cause: 24-hour window closed (needs an approved template). See README.
                log.warning("WhatsApp send failed (%s): %s", r.status_code, r.text[:300])

    async def stop(self):
        await self.http.aclose()
