"""Log xoay vòng và bộ lọc che secret (R13, FR-022, SC-007)."""

from __future__ import annotations

import logging
import logging.handlers
import re
import threading
from pathlib import Path

_SECRETS: set[str] = set()
_LOCK = threading.Lock()
_URL_QUERY = re.compile(r"(https?://[^\s?\"']+)\?[^\s\"']*")
MASK = "***"


def register_secret(value: str | None) -> None:
    """Đăng ký một giá trị secret: từ đây mọi log chứa nó đều bị che."""
    if not value:
        return
    value = str(value).strip()
    if len(value) < 4:
        return
    with _LOCK:
        _SECRETS.add(value)


def clear_secrets() -> None:
    with _LOCK:
        _SECRETS.clear()


def redact_url(url: str | None) -> str:
    """Bỏ query string (thường chứa token) khỏi URL trước khi ghi log hoặc in ra."""
    if not url:
        return ""
    return _URL_QUERY.sub(lambda m: f"{m.group(1)}?{MASK}", str(url))


def redact(text: str) -> str:
    if not text:
        return text
    with _LOCK:
        secrets = sorted(_SECRETS, key=len, reverse=True)
    for secret in secrets:
        if secret in text:
            text = text.replace(secret, MASK)
    return redact_url(text)


def mask_tail(value: str | None) -> str:
    """Hiện secret dạng ****abcd."""
    if not value:
        return "(trống)"
    return "****" + value[-4:]


class SecretRedactingFilter(logging.Filter):
    """Che secret trong nội dung log trước khi handler ghi ra."""

    def filter(self, record: logging.LogRecord) -> bool:
        try:
            message = record.getMessage()
        except Exception:  # pragma: no cover - message lỗi định dạng
            message = str(record.msg)
        record.msg = redact(message)
        record.args = None
        return True


class RedactingFormatter(logging.Formatter):
    """Che lần nữa trên toàn bộ dòng log, kể cả traceback."""

    def format(self, record: logging.LogRecord) -> str:
        return redact(super().format(record))


def setup_logging(log_dir: Path, level: int = logging.INFO, console: bool = False) -> None:
    log_dir.mkdir(parents=True, exist_ok=True)
    root = logging.getLogger()
    for handler in list(root.handlers):
        root.removeHandler(handler)
    formatter = RedactingFormatter("%(asctime)s %(levelname)s %(name)s: %(message)s")
    handlers: list[logging.Handler] = [
        logging.handlers.RotatingFileHandler(
            log_dir / "ezviz-monitor.log", maxBytes=5 * 1024 * 1024, backupCount=5, encoding="utf-8"
        )
    ]
    if console:
        handlers.append(logging.StreamHandler())
    for handler in handlers:
        handler.setFormatter(formatter)
        handler.addFilter(SecretRedactingFilter())
        root.addHandler(handler)
    root.setLevel(level)
    # URL của Telegram chứa token bot: không cho httpx/httpcore ghi URL ở mức INFO/DEBUG.
    logging.getLogger("httpx").setLevel(logging.WARNING)
    logging.getLogger("httpcore").setLevel(logging.WARNING)
