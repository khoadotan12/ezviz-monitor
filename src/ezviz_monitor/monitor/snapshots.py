"""Ảnh chụp định kỳ trong giờ mở cửa và Chụp ngay (feature 001 US4, feature 002 FR-110/FR-111).

Mỗi camera có chu kỳ riêng (`Camera.snapshot_interval`). Lượt bị lỡ (Mac ngủ, lỗi) không được chụp bù:
lượt kế tiếp luôn tính từ lúc vừa xét, nên sau khi thức dậy chỉ chụp một ảnh rồi theo chu kỳ.

Chụp thành công (định kỳ hay Chụp ngay) thì lượt định kỳ kế tiếp = giờ chụp thật + chu kỳ của camera đó (005).
Chụp lỗi không đổi lịch. Sau khi khởi động lại, lịch được dựng lại từ `last_capture_at` trong state DB.
"""

from __future__ import annotations

import logging
import shutil
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

from ezviz_monitor.clock import Clock, iso, parse_iso
from ezviz_monitor.config import Camera, Config
from ezviz_monitor.ezviz.client import EzvizClient
from ezviz_monitor.ezviz.errors import AuthError, EzvizError, RateLimitError
from ezviz_monitor.monitor.closed_days import MAX_AHEAD_DAYS
from ezviz_monitor.monitor.modes import CUSTOMER_COUNT, Modes
from ezviz_monitor.store.events_log import EventsLog, build_record
from ezviz_monitor.store.media import DownloadError, MediaStore
from ezviz_monitor.store.state import StateDB

log = logging.getLogger("ezviz_monitor.snapshot")

TICK_SECONDS = 5
MIN_GAP_SECONDS = 4  # EZVIZ báo 20008 nếu chụp cùng camera quá nhanh (T085)


class SnapshotError(Exception):
    """Lượt chụp không thành công; thông điệp đã nói rõ lý do và cách xử lý."""


class SnapshotService:
    def __init__(self, config: Config, client: EzvizClient, state: StateDB, events: EventsLog, media: MediaStore,
                 modes: Modes, clock: Clock) -> None:
        self.config = config
        self.client = client
        self.state = state
        self.events = events
        self.media = media
        self.modes = modes
        self.clock = clock
        self.next_due: dict[str, datetime | None] = {}
        self._skipped: set[str] = set()  # camera đã có bản ghi `capture_skipped` trong đợt offline này

    # ------------------------------------------------------------ lịch

    def interval(self, camera: Camera) -> int:
        return camera.snapshot_interval(self.config.schedule)

    def _in_hours(self, when: datetime) -> bool:
        return self.modes.window_for(when) == CUSTOMER_COUNT

    def _due(self, camera: Camera) -> datetime | None:
        """Lượt định kỳ kế tiếp đã biết; chưa có (vừa khởi động) thì tính từ lần chụp thành công gần nhất."""
        if camera.name in self.next_due:
            return self.next_due[camera.name]
        last = self.state.get_camera_state(camera.serial).get("last_capture_at")
        if not last:
            return None
        try:
            return parse_iso(last).astimezone(self.clock.tz) + timedelta(seconds=self.interval(camera))
        except ValueError:
            return None

    def _next_opening(self, when: datetime) -> datetime | None:
        """Thời điểm sớm nhất từ `when` nằm trong giờ mở cửa, bỏ qua ngày nghỉ. None nếu nghỉ suốt thời gian tới."""
        if self._in_hours(when):
            return when
        for ahead in range(MAX_AHEAD_DAYS + 2):
            day = when.date() + timedelta(days=ahead)
            start, _ = self.modes.open_bounds(day, self.clock.tz)
            if when < start and not self.modes.is_closed(day):
                return start
        return None

    def next_capture_at(self, camera: Camera) -> datetime | None:
        """Lần chụp định kỳ tới của camera (để hiện trên giao diện); None nếu camera không chụp định kỳ."""
        if not camera.enabled or self.interval(camera) <= 0:
            return None
        now = self.clock.now()
        due = self._due(camera)
        return self._next_opening(max(due, now) if due is not None else now)

    def tick(self) -> None:
        """Job của scheduler: chụp các camera đã tới lượt trong giờ mở cửa."""
        now = self.clock.now()
        for camera in self.config.enabled_cameras:
            interval = self.interval(camera)
            if interval <= 0 or not self._in_hours(now):
                continue
            due = self._due(camera)
            if due is not None and now < due:
                continue
            self.next_due[camera.name] = now + timedelta(seconds=interval)
            if self.state.get_camera_state(camera.serial).get("online") == 0:
                self._skip_offline(camera, now)
                continue
            self._skipped.discard(camera.name)
            try:
                self.capture(camera, source="live")
            except SnapshotError as exc:
                log.warning("%s: bỏ lượt chụp định kỳ — %s", camera.name, exc)

    def _skip_offline(self, camera: Camera, now: datetime) -> None:
        """Camera offline: bỏ lượt chụp; ghi 1 bản ghi `capture_skipped` cho mỗi đợt offline, không thông báo (T086)."""
        self.state.update_camera_state(camera.serial,
                                       last_capture_error="camera đang offline, sẽ chụp lại khi camera online")
        if camera.name in self._skipped:
            return
        self._skipped.add(camera.name)
        self.events.append(build_record(
            type="status", camera=camera.name, device_serial=camera.serial, when=now,
            window=self.modes.window_for(now), abnormal=False, source="live", camera_online=False,
            status_kind="capture_skipped",
        ))
        log.info("%s: offline, tạm bỏ ảnh định kỳ cho tới khi camera online", camera.name)

    # ------------------------------------------------------------ chụp

    def _check_disk(self) -> None:
        try:
            free_gb = shutil.disk_usage(self._existing(self.config.data_dir)).free / 1024**3
        except OSError as exc:
            raise SnapshotError(f"không đọc được dung lượng ổ đĩa: {exc}") from None
        if free_gb < self.config.disk.min_free_gb:
            raise SnapshotError(
                f"ổ đĩa chỉ còn {free_gb:.1f} GB (< {self.config.disk.min_free_gb:g} GB). "
                "Giải phóng dung lượng hoặc giảm số ngày lưu trong Settings."
            )

    @staticmethod
    def _existing(path: Path) -> Path:
        while not path.exists() and path != path.parent:
            path = path.parent
        return path

    def _fail(self, camera: Camera, message: str) -> SnapshotError:
        self.state.update_camera_state(camera.serial, last_capture_error=message)
        return SnapshotError(message)

    def capture(self, camera: Camera, source: str = "manual") -> dict[str, Any]:
        """Chụp 1 ảnh, lưu vào `snapshots/<camera>/`, ghi 1 dòng `scheduled`. Lỗi → SnapshotError.

        Lỗi xác thực và giới hạn lượt gọi được ném lại để scheduler giãn chu kỳ (R8 của 001).
        """
        if not camera.enabled:
            raise SnapshotError(f"{camera.name} đang tắt giám sát; bật lại trong Settings để chụp")
        st = self.state.get_camera_state(camera.serial)
        if st.get("online") == 0:
            raise self._fail(camera, "camera đang offline, sẽ chụp lại khi camera online")
        try:
            self._check_disk()
        except SnapshotError as exc:
            raise self._fail(camera, str(exc)) from None
        when = self.clock.now()
        last = st.get("last_capture_at")
        if last and (when - parse_iso(last)).total_seconds() < MIN_GAP_SECONDS:
            raise SnapshotError(f"vừa chụp {camera.name} xong, chờ vài giây rồi thử lại")
        try:
            url = self.client.capture(camera.serial, camera.channel)
        except (AuthError, RateLimitError) as exc:
            self.state.update_camera_state(camera.serial, last_capture_error=str(exc))
            raise
        except EzvizError as exc:
            raise self._fail(camera, f"EZVIZ không chụp được ảnh: {exc}") from None
        try:
            rel = self.media.download(url, "snapshots", camera.name, when)
        except DownloadError as exc:
            raise self._fail(camera, f"tải ảnh lỗi: {exc}. Sẽ thử lại ở lượt sau") from None
        except OSError as exc:
            raise self._fail(camera, f"không ghi được ảnh vào {self.config.data_dir}: {exc}") from None
        record = build_record(
            id=f"snap-{camera.name}-{Path(rel).stem}",
            type="scheduled",
            camera=camera.name,
            device_serial=camera.serial,
            when=when,
            window=self.modes.window_for(when),
            abnormal=False,
            source=source,
            camera_online=True if st.get("online") else None,
            image=rel,
            image_status="ok",
        )
        self.events.append(record)
        self.state.update_camera_state(camera.serial, last_capture_at=iso(when), last_capture_image=rel,
                                       last_capture_error=None)
        # Lượt định kỳ kế tiếp tính từ giờ chụp thật, cả khi Chụp ngay (005 §3).
        interval = self.interval(camera)
        if interval > 0:
            self.next_due[camera.name] = when + timedelta(seconds=interval)
        log.info("%s: đã chụp ảnh %s%s", camera.name, rel, " (chụp ngay)" if source == "manual" else "")
        return record
