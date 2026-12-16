"""Nhận sự kiện: bắt kịp + poll, khử trùng, lưu, phân loại bất thường, thử tải lại ảnh (R5)."""

from __future__ import annotations

import logging
from collections import defaultdict
from datetime import datetime, timedelta
from typing import Any

from ezviz_monitor.clock import Clock, dmy, dt_to_ms, hm, hms, iso, ms_to_dt, parse_iso
from ezviz_monitor.config import Camera, Config
from ezviz_monitor.ezviz.client import Alarm, EzvizClient
from ezviz_monitor.ezviz.errors import AuthError, RateLimitError
from ezviz_monitor.monitor.modes import AFTER_HOURS, CUSTOMER_COUNT, Modes
from ezviz_monitor.notify.dispatcher import AbnormalGrouper, Dispatcher, Notification
from ezviz_monitor.store.events_log import EventsLog, build_record
from ezviz_monitor.store.media import DownloadError, MediaStore
from ezviz_monitor.store.state import NOT_NEEDED, StateDB

log = logging.getLogger(__name__)

LOOKBACK = timedelta(minutes=10)
CLOUD_RETENTION = timedelta(days=7)
FIRST_RUN_WINDOW = timedelta(hours=24)
RETRY_WINDOW = timedelta(hours=24)

EVENT_LABELS = {
    10002: "Phát hiện chuyển động",
    10013: "Vượt đường kẻ",
    10014: "Xâm nhập vùng",
}


def event_label(alarm_type: int | None, alarm_name: str = "") -> str:
    if alarm_type in EVENT_LABELS:
        return EVENT_LABELS[alarm_type]  # type: ignore[index]
    return alarm_name or f"Sự kiện {alarm_type}"


def record_id_for(alarm_id: str) -> str:
    return f"ezviz-{alarm_id}"


class AlarmService:
    def __init__(
        self,
        config: Config,
        client: EzvizClient,
        state: StateDB,
        events: EventsLog,
        media: MediaStore,
        modes: Modes,
        clock: Clock,
        dispatcher: Dispatcher,
        grouper: AbnormalGrouper,
    ) -> None:
        self.config = config
        self.client = client
        self.state = state
        self.events = events
        self.media = media
        self.modes = modes
        self.clock = clock
        self.dispatcher = dispatcher
        self.grouper = grouper
        self.catchup_runs = 0

    # ------------------------------------------------------------ chọn camera

    def active_cameras(self) -> list[Camera]:
        return [
            c for c in self.config.enabled_cameras if not self.state.get_camera_state(c.serial)["missing_from_account"]
        ]

    def _camera_online(self, camera: Camera) -> bool | None:
        online = self.state.get_camera_state(camera.serial).get("online")
        return None if online is None else bool(online)

    # ------------------------------------------------------------ khoảng thời gian cần lấy

    def fetch_window(self, camera: Camera, now: datetime) -> tuple[datetime, datetime | None]:
        """(start, gap_from): gap_from khác None khi checkpoint cũ hơn giới hạn 7 ngày của cloud."""
        cp = self.state.get_checkpoint(camera.serial) or {}
        anchors = []
        if cp.get("last_alarm_time_ms"):
            anchors.append(ms_to_dt(cp["last_alarm_time_ms"], self.clock.tz))
        if cp.get("last_poll_at"):
            anchors.append(parse_iso(cp["last_poll_at"]))
        if not anchors:
            return now - FIRST_RUN_WINDOW, None  # lần đầu: chỉ 24 giờ gần nhất (FR-006)
        anchor = max(anchors) - LOOKBACK
        oldest = now - CLOUD_RETENTION
        if anchor < oldest:
            return oldest, anchor
        return anchor, None

    # ------------------------------------------------------------ nhận một camera

    def ingest(self, camera: Camera, source: str) -> list[dict[str, Any]]:
        """Lấy sự kiện mới của một camera, lưu theo thứ tự an toàn, trả các bản ghi mới."""
        now = self.clock.now()
        start, _ = self.fetch_window(camera, now)
        alarms = self.client.alarm_list(camera.serial, dt_to_ms(start), dt_to_ms(now))
        camera_online = None if source == "catchup" else self._camera_online(camera)
        new: list[dict[str, Any]] = []
        for alarm in alarms:
            record = self._store_alarm(camera, alarm, source, camera_online)
            if record:
                new.append(record)
        # Ghi cả khi không có sự kiện mới: poll sau biết lần lấy thành công gần nhất (N1).
        self.state.set_last_poll(camera.serial, iso(now))
        return new

    def _store_alarm(
        self, camera: Camera, alarm: Alarm, source: str, camera_online: bool | None
    ) -> dict[str, Any] | None:
        rid = record_id_for(alarm.alarm_id)
        if self.state.is_seen(alarm.alarm_id):
            return None
        existing = self.events.latest(rid)
        if existing:
            # Tiến trình trước chết giữa bước 3 và 4: JSONL đã có, chỉ cần bù seen_alarm.
            self.state.record_seen(alarm.alarm_id, camera.serial, alarm.alarm_time_ms, rid,
                                   existing.get("image_status", "missing"))
            return None
        when = ms_to_dt(alarm.alarm_time_ms, self.clock.tz)
        window = self.modes.window_for(when)
        abnormal = self.modes.is_abnormal(alarm.alarm_type, when)
        image: str | None = None
        seen_status: str
        if window == AFTER_HOURS and not abnormal:
            image_status, seen_status = "missing", NOT_NEEDED  # FR-039a: chỉ ghi metadata
        elif alarm.image_encrypted:
            image_status = seen_status = "encrypted"
        elif not alarm.pic_url:
            image_status = seen_status = "missing"
        else:
            try:
                image = self.media.download(alarm.pic_url, "snapshots", camera.name, when)
                image_status = seen_status = "ok"
            except DownloadError as exc:
                log.warning("Không tải được ảnh sự kiện %s: %s", rid, exc)
                image_status = seen_status = "failed"
        record = build_record(
            id=rid,
            type="event",
            camera=camera.name,
            device_serial=camera.serial,
            when=when,
            window=window,
            abnormal=abnormal,
            source=source,
            camera_online=camera_online,
            event_type=alarm.alarm_type,
            event_name=alarm.alarm_name,
            image=image,
            image_status=image_status,
        )
        self.events.append(record)
        self.state.record_seen(alarm.alarm_id, camera.serial, alarm.alarm_time_ms, rid, seen_status)
        return record

    # ------------------------------------------------------------ bắt kịp (US2)

    def catchup(self) -> list[dict[str, Any]]:
        """Bắt kịp mọi camera, gửi 1 tin tổng hợp nếu có sự kiện mới (FR-002, FR-006, FR-015)."""
        self.catchup_runs += 1
        now = self.clock.now()
        since_candidates = []
        gaps: list[tuple[str, datetime, datetime]] = []
        records: list[dict[str, Any]] = []
        for camera in self.active_cameras():
            start, gap_from = self.fetch_window(camera, now)
            cp = self.state.get_checkpoint(camera.serial) or {}
            if cp.get("last_poll_at"):
                since_candidates.append(parse_iso(cp["last_poll_at"]))
            if gap_from is not None:
                log.warning(
                    "%s: sự kiện từ %s đến %s đã quá 7 ngày, cloud không còn giữ",
                    camera.name, iso(gap_from), iso(start),
                )
                gaps.append((camera.name, gap_from, start))
            try:
                records.extend(self.ingest(camera, "catchup"))
            except (AuthError, RateLimitError):
                raise
            except Exception as exc:  # mất mạng: lượt poll sau thấy checkpoint cũ và bắt kịp lại
                log.warning("Bắt kịp %s lỗi: %s", camera.name, exc)
        if records or gaps:
            since = min(since_candidates) if since_candidates else now - FIRST_RUN_WINDOW
            self.dispatcher.send(self._catchup_summary(records, gaps, since, now))
        return records

    def _catchup_summary(
        self, records: list[dict[str, Any]], gaps: list[tuple[str, datetime, datetime]], since: datetime,
        now: datetime,
    ) -> Notification:
        title = f"📥 Trong lúc Mac tắt ({hm(since)} {since.strftime('%d/%m')} → {hm(now)} {now.strftime('%d/%m')}):"
        lines: list[str] = []
        by_camera: dict[str, list[dict[str, Any]]] = defaultdict(list)
        for r in sorted(records, key=lambda r: r["timestamp"]):
            by_camera[r["camera"]].append(r)
        photos: list[str] = []
        for camera, rows in by_camera.items():
            abnormal = [r for r in rows if r["abnormal"]]
            people = [r for r in rows if r["window"] == CUSTOMER_COUNT and self.modes.is_person(r["event_type"])]
            if abnormal:
                times = ", ".join(hm(parse_iso(r["timestamp"])) for r in abnormal[:20])
                more = "…" if len(abnormal) > 20 else ""
                lines.append(f"• {camera}: {len(abnormal)} bất thường ngoài giờ ({times}{more})")
                photos.extend(r["image"] for r in abnormal if r["image_status"] == "ok" and r.get("image"))
            if people:
                lines.append(f"• {camera}: {len(people)} lượt có người trong giờ mở cửa (đã lưu để thống kê)")
            other = len(rows) - len(abnormal) - len(people)
            if other > 0 and not abnormal and not people:
                lines.append(f"• {camera}: {other} sự kiện khác (đã lưu)")
        for camera, gap_from, gap_to in gaps:
            lines.append(
                f"⚠️ {camera}: không lấy lại được sự kiện {hm(gap_from)} {gap_from.strftime('%d/%m')} → "
                f"{hm(gap_to)} {gap_to.strftime('%d/%m')} (cloud chỉ giữ 7 ngày)"
            )
        return Notification(title=title, body="\n".join(lines), photos=photos[:10])

    # ------------------------------------------------------------ poll (US3)

    def poll(self) -> list[dict[str, Any]]:
        """Poll sự kiện mới. Lần lấy thành công gần nhất cũ hơn 2 chu kỳ (mất mạng lâu) → bắt kịp (FR-002)."""
        now = self.clock.now()
        stale_after = timedelta(seconds=2 * self.config.schedule.alarm_poll_seconds)
        for camera in self.active_cameras():
            cp = self.state.get_checkpoint(camera.serial) or {}
            last = cp.get("last_poll_at")
            if not last or now - parse_iso(last) > stale_after:
                log.info("Lần lấy sự kiện gần nhất đã cũ (%s): chạy bắt kịp thay cho poll", last)
                return self.catchup()
        records: list[dict[str, Any]] = []
        for camera in self.active_cameras():
            for record in self.ingest(camera, "live"):
                records.append(record)
                if record["abnormal"]:
                    self.grouper.on_abnormal(record, self.abnormal_notification(record))
        return records

    @staticmethod
    def abnormal_notification(record: dict[str, Any]) -> Notification:
        when = parse_iso(record["timestamp"])
        photos = [record["image"]] if record.get("image_status") == "ok" and record.get("image") else []
        return Notification(
            title=f"🚨 {record['camera']} · {event_label(record.get('event_type'), record.get('event_name', ''))}",
            body=f"{hms(when)} · {dmy(when)} (ngoài giờ)",
            photos=photos,
        )

    # ------------------------------------------------------------ thử tải lại ảnh (T055)

    def retry_images(self) -> int:
        now = self.clock.now()
        rows = self.state.retry_candidates(dt_to_ms(now - RETRY_WINDOW))
        by_serial: dict[str, list[dict[str, Any]]] = defaultdict(list)
        for row in rows:
            by_serial[row["serial"]].append(row)
        cameras = {c.serial: c for c in self.config.enabled_cameras}
        fixed = 0
        for serial, items in by_serial.items():
            camera = cameras.get(serial)
            if not camera:
                continue
            start = min(r["alarm_time_ms"] for r in items) - 60_000
            end = max(r["alarm_time_ms"] for r in items) + 60_000
            fresh = {a.alarm_id: a for a in self.client.alarm_list(serial, start, end)}
            for row in items:
                alarm = fresh.get(row["alarm_id"])
                if not alarm or not alarm.pic_url:
                    continue
                latest = self.events.latest(row["record_id"])
                if not latest:
                    continue
                when = ms_to_dt(alarm.alarm_time_ms, self.clock.tz)
                if alarm.image_encrypted:
                    self.state.set_image_status(alarm.alarm_id, "encrypted")
                    self.events.append({**latest, "image": None, "image_status": "encrypted"})
                    continue
                try:
                    image = self.media.download(alarm.pic_url, "snapshots", camera.name, when)
                except DownloadError:
                    self.state.set_image_status(alarm.alarm_id, "failed")
                    continue
                self.events.append({**latest, "image": image, "image_status": "ok"})
                self.state.set_image_status(alarm.alarm_id, "ok")
                fixed += 1
        return fixed
