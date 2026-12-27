"""Ngày quán nghỉ (010): cả ngày không chụp ảnh định kỳ, không tự tải video thẻ nhớ.

- Người dùng chọn trong app (nút "Hôm nay nghỉ" hoặc lịch trong Settings); lưu trong state DB, có hiệu lực ngay,
  không phải khởi động lại giám sát.
- Ngày nghỉ được coi là ngoài giờ suốt cả ngày: vẫn lưu sự kiện và báo camera mất kết nối; chụp tay, tải tay vẫn dùng được.
- Tới giờ đóng cửa mà vẫn là ngày nghỉ thì xoá video thẻ nhớ và ảnh định kỳ của ngày đó lưu trước lúc đặt nghỉ
  (`ClosedMedia`).
- Ngày đã qua được giữ lại để dữ liệu cho ChatGPT ghi đúng là quán nghỉ, không phải thiếu dữ liệu.
"""

from __future__ import annotations

import logging
from datetime import date, datetime, timedelta
from typing import TYPE_CHECKING, Any, Callable

from ezviz_monitor.clock import Clock, date_str, iso, parse_iso
from ezviz_monitor.config import Config
from ezviz_monitor.monitor.media_retention import cleanup_media
from ezviz_monitor.store.events_log import EventsLog
from ezviz_monitor.store.state import StateDB

if TYPE_CHECKING:
    from ezviz_monitor.monitor.auto_playback import AutoPlayback

log = logging.getLogger("ezviz_monitor.closed_days")

MAX_AHEAD_DAYS = 366
README_PAST_DAYS = 30
CLEAR_SECONDS = 5
# Lượt tự tải bị dừng có thể kịp lưu nốt một đoạn ngay sau lúc đặt nghỉ.
CLEAR_MARGIN = timedelta(minutes=1)


class ClosedDays:
    def __init__(self, state: StateDB, clock: Clock) -> None:
        self.state = state
        self.clock = clock

    def is_closed(self, day: date) -> bool:
        return self.state.is_closed_day(date_str(day))

    def upcoming(self) -> list[str]:
        """Hôm nay (nếu nghỉ) và các ngày nghỉ sắp tới, YYYY-MM-DD tăng dần."""
        return self.state.closed_days(date_str(self.clock.now()))

    def for_readme(self) -> list[str]:
        return self.state.closed_days(date_str(self.clock.now() - timedelta(days=README_PAST_DAYS)))

    def change(self, days: Any, closed: Any) -> list[str]:
        """Đặt hoặc bỏ nghỉ cho các ngày; trả về những ngày thật sự đổi. Sai một ngày thì không đổi gì."""
        if not isinstance(days, list) or not days or not isinstance(closed, bool):
            raise ValueError("Yêu cầu đổi ngày nghỉ không hợp lệ")
        today = self.clock.now().date()
        wanted: set[str] = set()
        for text in days:
            try:
                day = date.fromisoformat(text)
            except (TypeError, ValueError):
                raise ValueError("Yêu cầu đổi ngày nghỉ không hợp lệ") from None
            if day < today:
                raise ValueError("Không đổi được ngày đã qua")
            if day > today + timedelta(days=MAX_AHEAD_DAYS):
                raise ValueError("Chỉ đặt được ngày nghỉ trong vòng một năm tới")
            wanted.add(date_str(day))
        current = set(self.state.closed_days(date_str(today)))
        changed = sorted(wanted - current if closed else wanted & current)
        if changed:
            self.state.set_closed_days(changed, closed, iso(self.clock.now()))
            text = ", ".join(f"{d[8:]}/{d[5:7]}" for d in changed)
            if closed:
                log.info("Đặt ngày nghỉ: %s", text)
            else:
                log.info("Bỏ ngày nghỉ: %s", text)
        return changed


class ClosedMedia:
    """Tới giờ đóng cửa của ngày nghỉ mà chưa mở cửa lại: xoá thứ app lỡ tự thu của ngày đó, một lần.

    - Video thẻ nhớ lưu trước lúc đặt nghỉ. Sau lúc đó app không tự tải nữa, nên file mới hơn là do người dùng tải tay.
    - Ảnh định kỳ app tự chụp trước lúc đặt nghỉ. Dòng của ảnh trong events.jsonl được ghi lại là `missing`.
    Giữ nguyên: ảnh Chụp ngay, ảnh kèm sự kiện (có người, chuyển động) và clip.
    App không chạy lúc đóng cửa thì xoá ở lần chạy sau.
    """

    def __init__(self, config: Config, state: StateDB, events: EventsLog, clock: Clock, auto: AutoPlayback,
                 on_cleared: Callable[[list[str]], None] | None = None) -> None:
        self.config = config
        self.state = state
        self.events = events
        self.clock = clock
        self.auto = auto
        self.on_cleared = on_cleared

    def tick(self) -> None:
        now = self.clock.now()
        for row in self.state.closed_days_to_clear(date_str(now)):
            day = date.fromisoformat(row["date"])
            if now < datetime.combine(day, self.config.schedule.open_end, tzinfo=self.clock.tz):
                continue
            if self.auto.downloading(row["date"]):
                continue  # lượt vừa bị dừng còn đang đóng file: chờ lượt sau
            before = parse_iso(row["closed_at"]) + CLEAR_MARGIN
            videos = cleanup_media(self.config.data_dir, [day], roots=("playback",), saved_before=before.timestamp())
            photos = self._clear_photos(day, before)
            self.state.mark_closed_day_cleared(row["date"])
            if videos.files or photos:
                log.info("Quán nghỉ ngày %s: đã xoá %d video và %d ảnh tự chụp", f"{day:%d/%m}", len(videos.files), photos)
            for camera in sorted({p.relative_to(self.config.data_dir).parts[1] for p in videos.files}):
                if self.auto.on_saved:
                    self.auto.on_saved(camera, row["date"])  # app làm mới danh sách video
            if self.on_cleared:
                self.on_cleared([row["date"]])

    def _clear_photos(self, day: date, before: datetime) -> int:
        data = self.config.data_dir
        taken = [r for r in self.events.records()
                 if r.get("type") == "scheduled" and r.get("source") == "live" and r.get("date") == date_str(day)
                 and r.get("image_status") == "ok" and r.get("image") and parse_iso(r["timestamp"]) < before]
        if not taken:
            return 0
        result = cleanup_media(data, [day], roots=("snapshots",), saved_before=before.timestamp(),
                               only={data / r["image"] for r in taken})
        for record in taken:
            if not (data / record["image"]).exists():
                self.events.append({**record, "image": None, "image_status": "missing"})
        return len(result.files)
