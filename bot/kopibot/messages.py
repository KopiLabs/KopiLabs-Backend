"""Channel-neutral message types.

The engine only ever sees `Incoming` and returns `Outgoing`. Each channel
adapter (Telegram, WhatsApp, terminal) turns these into its own format, so the
same booking logic works everywhere.
"""
from __future__ import annotations

from dataclasses import dataclass, field


@dataclass
class Button:
    label: str          # what the user sees
    data: str           # short id sent back when pressed (keep < 60 chars)


@dataclass
class Reply:
    text: str
    # Rows of buttons. Adapters decide how to render (inline keyboard, WhatsApp list, numbers).
    buttons: list[list[Button]] = field(default_factory=list)

    def flat_buttons(self) -> list[Button]:
        return [b for row in self.buttons for b in row]


@dataclass
class Incoming:
    channel: str            # "telegram" | "whatsapp" | "cli"
    chat_id: str            # the person's id on that channel
    name: str = ""          # display name from the channel, if any
    text: str | None = None     # typed text
    button: str | None = None   # Button.data, if they pressed a button


@dataclass
class Outgoing:
    channel: str
    chat_id: str
    reply: Reply
