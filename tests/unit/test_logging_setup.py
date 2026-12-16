"""T011: che secret trong log (R13)."""

from __future__ import annotations

import logging
from pathlib import Path

from ezviz_monitor.logging_setup import mask_tail, redact, redact_url, register_secret, setup_logging


def test_registered_secret_is_masked() -> None:
    register_secret("SUPERSECRETVALUE")
    assert redact("token=SUPERSECRETVALUE ở đây") == "token=*** ở đây"


def test_url_query_masked() -> None:
    url = "https://pics.example/a.jpg?Expires=1&token=PICTOKEN123"
    assert redact_url(url) == "https://pics.example/a.jpg?***"
    assert "PICTOKEN123" not in redact(f"tải {url} lỗi")


def test_mask_tail() -> None:
    assert mask_tail("abcdef9f3a") == "****9f3a"
    assert mask_tail("") == "(trống)"


def test_log_file_never_contains_secret(tmp_path: Path) -> None:
    setup_logging(tmp_path)
    register_secret("at.ACCESS-TOKEN-XYZ")
    register_secret("123456:BOTTOKEN")
    logger = logging.getLogger("ezviz_monitor.test")
    logger.info("gọi với token %s", "at.ACCESS-TOKEN-XYZ")
    logger.warning("url https://api.telegram.org/bot123456:BOTTOKEN/sendMessage")
    try:
        raise RuntimeError("lỗi chứa at.ACCESS-TOKEN-XYZ")
    except RuntimeError:
        logger.exception("có lỗi")
    for handler in logging.getLogger().handlers:
        handler.flush()
    text = (tmp_path / "ezviz-monitor.log").read_text(encoding="utf-8")
    assert "at.ACCESS-TOKEN-XYZ" not in text
    assert "BOTTOKEN" not in text
    assert "***" in text
    assert logging.getLogger("httpx").level == logging.WARNING
    assert logging.getLogger("httpcore").level == logging.WARNING
