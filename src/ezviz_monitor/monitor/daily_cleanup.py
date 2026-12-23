"""Dọn dữ liệu cũ mỗi ngày một lần, chỉ khi người dùng đồng ý trong app (007).

`check()` tìm dữ liệu tới lượt dọn và lập một đề nghị (`prompt`); app hiện hộp thoại rồi gọi `answer()`:
- Đồng ý: xoá đúng những file đã liệt kê lúc hỏi. File xuất hiện sau đó để lượt sau.
- Huỷ: không xoá gì; ngày bị hoãn được nhớ trong state DB, hôm sau hỏi lại cùng ngày N-4 mới.
Không ai trả lời thì đề nghị vẫn chờ; qua ngày mới, đề nghị mới gồm cả các ngày đang chờ.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass, field
from datetime import date, datetime
from pathlib import Path
from typing import Any, Callable

from ezviz_monitor.clock import Clock, date_str
from ezviz_monitor.config import Config
from ezviz_monitor.monitor.media_retention import cleanup_media, days_with_files, target_day
from ezviz_monitor.monitor.retention import CleanupResult, cleanup
from ezviz_monitor.store.events_log import EventsLog
from ezviz_monitor.store.state import StateDB

log = logging.getLogger("ezviz_monitor.retention")


class StalePrompt(ValueError):
    """Đề nghị đã đổi (sang ngày mới, đã trả lời) trong lúc hộp thoại còn mở."""


@dataclass
class CleanupPrompt:
    asked_at: datetime
    days: list[date]
    files: list[Path]
    snapshots: int
    playback: int
    bytes: int
    old: CleanupResult  # dòng events.jsonl và clip quá `retention_days`
    old_files: list[Path] = field(default_factory=list)  # phần của `old` chưa có trong `files`

    @property
    def id(self) -> str:
        days = ",".join(date_str(d) for d in self.days)
        return f"{date_str(self.asked_at)}|{days}|{len(self.files)}|{self.bytes}|{self.old.lines_removed}|{len(self.old_files)}"

    def payload(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "days": [date_str(d) for d in self.days],
            "snapshots": self.snapshots,
            "playback": self.playback,
            "bytes": self.bytes,
            "old_before": self.old.cutoff,
            "old_lines": self.old.lines_removed,
            "old_files": len(self.old_files),
        }


def due_days(state: StateDB, today: date, retention_days: int) -> list[date]:
    """Ngày N-4 và các ngày bị hoãn trước đó. Ngày hoãn mới hơn N-4 (vừa tăng số ngày giữ) thì chưa tới lượt."""
    target = target_day(today, retention_days)
    return sorted({target} | {d for d in state.media_cleanup_pending if d <= target})


class DailyCleanup:
    def __init__(self, config: Config, state: StateDB, events: EventsLog, clock: Clock,
                 busy: Callable[[Path], bool] | None = None) -> None:
        self.config = config
        self.state = state
        self.events = events
        self.clock = clock
        self.busy = busy
        self.prompt: CleanupPrompt | None = None

    def check(self) -> None:
        """Lập đề nghị dọn của hôm nay nếu chưa hỏi. Không xoá gì."""
        now = self.clock.now()
        today = now.date()
        if self.state.last_media_cleanup == date_str(today):
            self.prompt = None
            return
        if self.prompt and self.prompt.asked_at.date() == today:
            return
        data = self.config.data_dir
        media = cleanup_media(data, due_days(self.state, today, self.config.media_retention_days), dry_run=True,
                              busy=self.busy)
        old = cleanup(self.events, data, now, self.config.retention_days, dry_run=True)
        listed = set(media.files)
        old_files = [p for p in old.files if p not in listed]
        if not media.files and not old_files and not old.lines_removed:
            self.prompt = None
            self.state.set_last_media_cleanup(date_str(today))
            return
        days = media.days_found
        self.state.set_media_cleanup_pending(set(self.state.media_cleanup_pending) | set(days))
        snapshots = sum(1 for p in media.files if p.relative_to(data).parts[0] == "snapshots")
        self.prompt = CleanupPrompt(now, days, media.files, snapshots, len(media.files) - snapshots, media.bytes, old,
                                    old_files)
        log.info("Chờ bạn xác nhận dọn dữ liệu cũ: %d file (%.1f MB)", len(media.files) + len(old_files),
                 media.bytes / 1024**2)

    def answer(self, prompt_id: str, confirm: bool) -> dict[str, Any]:
        prompt = self.prompt
        if prompt is None or prompt.id != prompt_id:
            raise StalePrompt("Danh sách cần dọn đã đổi, app sẽ hỏi lại")
        # Trả lời xong là hết lượt của ngày đã hỏi, kể cả khi xoá lỗi: không hỏi dồn dập.
        self.prompt = None
        self.state.set_last_media_cleanup(date_str(prompt.asked_at))
        if not confirm:
            log.info("Bạn chọn chưa dọn dữ liệu cũ; ngày mai app hỏi lại")
            return {"deleted": 0}
        data = self.config.data_dir
        media = cleanup_media(data, prompt.days, busy=self.busy, only=set(prompt.files))
        old = cleanup(self.events, data, prompt.asked_at, self.config.retention_days)
        # Ngày còn file (đang tải, mới tải thêm, xoá lỗi) vẫn chờ để hôm sau hỏi lại.
        left = days_with_files(data)
        self.state.set_media_cleanup_pending({d for d in self.state.media_cleanup_pending if d in left})
        return {"deleted": len(media.files) + len(old.files)}
