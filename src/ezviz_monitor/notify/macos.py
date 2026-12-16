"""Thông báo macOS bằng `osascript`. Tiêu đề và nội dung truyền qua argv, không ghép vào script."""

from __future__ import annotations

import logging
import subprocess
from typing import Callable

log = logging.getLogger(__name__)

SCRIPT = "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run"


class MacNotifier:
    def __init__(self, runner: Callable[..., object] | None = None) -> None:
        self.runner = runner or subprocess.run

    def notify(self, title: str, body: str) -> bool:
        first_line = (body or "").strip().splitlines()[0] if (body or "").strip() else ""
        try:
            self.runner(
                ["osascript", "-e", SCRIPT, title[:120], first_line[:200]],
                check=False,
                capture_output=True,
                timeout=10,
            )
            return True
        except Exception as exc:  # osascript không có hoặc bị treo: không được làm dừng tool
            log.warning("Không hiện được thông báo macOS: %s", type(exc).__name__)
            return False
