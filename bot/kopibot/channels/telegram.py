"""Telegram adapter (free, no business verification — best for demos and pilots).

Get a token from @BotFather on Telegram, put it in .env as TELEGRAM_BOT_TOKEN.
"""
from __future__ import annotations

import logging

from telegram import InlineKeyboardButton, InlineKeyboardMarkup, Update
from telegram.constants import ParseMode
from telegram.error import BadRequest
from telegram.ext import Application, CallbackQueryHandler, ContextTypes, MessageHandler, filters

from ..messages import Incoming, Reply

log = logging.getLogger(__name__)


class TelegramChannel:
    name = "telegram"

    def __init__(self, token: str, on_incoming):
        """on_incoming: async function(Incoming) that runs the engine and sends replies."""
        self.on_incoming = on_incoming
        self.app = Application.builder().token(token).build()
        self.app.add_handler(CallbackQueryHandler(self._on_button))
        self.app.add_handler(MessageHandler(filters.TEXT, self._on_text))

    async def _on_text(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE):
        msg = update.effective_message
        user = update.effective_user
        if not msg or not user:
            return
        await self.on_incoming(Incoming("telegram", str(msg.chat_id), user.full_name or "", text=msg.text))

    async def _on_button(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE):
        q = update.callback_query
        await q.answer()
        try:  # remove the old buttons so people can't double-tap stale options
            await q.edit_message_reply_markup(None)
        except BadRequest:
            pass
        await self.on_incoming(Incoming("telegram", str(q.message.chat_id), q.from_user.full_name or "",
                                        button=q.data))

    async def send(self, chat_id: str, reply: Reply) -> None:
        markup = None
        if reply.buttons:
            markup = InlineKeyboardMarkup([[InlineKeyboardButton(b.label, callback_data=b.data[:64]) for b in row]
                                           for row in reply.buttons])
        try:
            await self.app.bot.send_message(chat_id, reply.text, parse_mode=ParseMode.MARKDOWN, reply_markup=markup)
        except BadRequest:  # stray * or _ in a name breaks Markdown — send it plain instead
            await self.app.bot.send_message(chat_id, reply.text.replace("*", ""), reply_markup=markup)

    # Lifecycle (used when running alongside the web server)
    async def start(self):
        await self.app.initialize()
        await self.app.start()
        await self.app.updater.start_polling(drop_pending_updates=True)
        log.info("Telegram bot polling")

    async def stop(self):
        await self.app.updater.stop()
        await self.app.stop()
        await self.app.shutdown()
