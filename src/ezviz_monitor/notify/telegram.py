"""Client Telegram Bot API. Token nằm trong URL nên URL không bao giờ được ghi log."""

from __future__ import annotations

import json
import logging
from pathlib import Path
from typing import Any

import httpx

from ezviz_monitor.logging_setup import register_secret
from ezviz_monitor.net import http_client

log = logging.getLogger(__name__)

API = "https://api.telegram.org"


class TelegramError(Exception):
    """Lỗi tạm thời (mạng, 5xx, 429): nên thử lại."""


class TelegramConfigError(TelegramError):
    """Token hoặc chat ID sai (401/400/403): thử lại cũng không được, cần sửa .env."""


class TelegramClient:
    def __init__(self, token: str, chat_id: str = "", http: httpx.Client | None = None) -> None:
        register_secret(token)
        register_secret(chat_id)
        self._token = token
        self.chat_id = chat_id
        self.http = http or http_client(timeout=30)

    def _call(self, method: str, data: dict[str, Any] | None = None, files: Any = None) -> Any:
        url = f"{API}/bot{self._token}/{method}"
        try:
            response = self.http.post(url, data=data, files=files)
        except httpx.HTTPError as exc:
            raise TelegramError(f"Lỗi mạng khi gọi Telegram ({type(exc).__name__})") from None
        try:
            body = response.json()
        except ValueError:
            body = {}
        if response.status_code == 401:
            raise TelegramConfigError("TELEGRAM_BOT_TOKEN sai hoặc bot đã bị xoá. Tạo lại token với @BotFather.")
        if response.status_code in (400, 403):
            desc = str(body.get("description", ""))
            if "chat not found" in desc.lower() or response.status_code == 403:
                raise TelegramConfigError(
                    "TELEGRAM_CHAT_ID sai hoặc bạn chưa nhắn /start cho bot. Nhắn /start rồi chạy lại setup."
                )
            raise TelegramConfigError(f"Telegram từ chối yêu cầu: {desc or 'Bad Request'}")
        if response.status_code != 200 or not body.get("ok"):
            raise TelegramError(f"Telegram trả lỗi HTTP {response.status_code}")
        return body.get("result")

    def send_message(self, text: str) -> None:
        self._call("sendMessage", {"chat_id": self.chat_id, "text": text})

    def send_photo(self, path: Path, caption: str = "") -> None:
        with open(path, "rb") as fh:
            self._call("sendPhoto", {"chat_id": self.chat_id, "caption": caption[:1024]}, {"photo": (path.name, fh)})

    def send_media_group(self, paths: list[Path], caption: str = "") -> None:
        paths = paths[:10]
        handles = [open(p, "rb") for p in paths]
        try:
            media = []
            files = {}
            for i, (p, fh) in enumerate(zip(paths, handles, strict=True)):
                key = f"photo{i}"
                item: dict[str, Any] = {"type": "photo", "media": f"attach://{key}"}
                if i == 0 and caption:
                    item["caption"] = caption[:1024]
                media.append(item)
                files[key] = (p.name, fh)
            self._call("sendMediaGroup", {"chat_id": self.chat_id, "media": json.dumps(media)}, files)
        finally:
            for fh in handles:
                fh.close()

    def get_updates(self) -> list[dict[str, Any]]:
        return list(self._call("getUpdates", {"timeout": 0}) or [])

    def latest_chat_id(self) -> str | None:
        """Chat ID của tin nhắn gần nhất gửi cho bot (người dùng nhắn /start)."""
        for update in reversed(self.get_updates()):
            message = update.get("message") or update.get("my_chat_member") or {}
            chat = message.get("chat") or {}
            if chat.get("id") is not None:
                return str(chat["id"])
        return None
