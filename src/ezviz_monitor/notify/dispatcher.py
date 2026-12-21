"""Gửi thông báo 2 kênh (FR-016), outbox thử lại Telegram, và gộp tin bất thường (FR-015)."""

from __future__ import annotations

import logging
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

from ezviz_monitor.clock import Clock, hm, iso, parse_iso
from ezviz_monitor.notify.macos import MacNotifier
from ezviz_monitor.notify.telegram import TelegramClient, TelegramError
from ezviz_monitor.store.state import StateDB

log = logging.getLogger(__name__)

BACKOFF_SECONDS = (30, 60, 120, 300, 900)
OUTBOX_TTL = timedelta(hours=24)


@dataclass
class Notification:
    title: str
    body: str = ""
    photos: list[str] = field(default_factory=list)  # đường dẫn tương đối với data/

    @property
    def text(self) -> str:
        return f"{self.title}\n{self.body}".strip()


class Dispatcher:
    def __init__(
        self,
        clock: Clock,
        state: StateDB,
        data_dir: Path,
        mac: MacNotifier,
        telegram: TelegramClient | None,
    ) -> None:
        self.clock = clock
        self.state = state
        self.data_dir = data_dir
        self.mac = mac
        self.telegram = telegram
        self.sent_log: list[Notification] = []  # để test và lệnh status xem lại

    # ------------------------------------------------------------ gửi

    def send(self, notification: Notification) -> None:
        """Hiện macOS ngay và gửi Telegram ngay; chỉ khi Telegram lỗi mới vào outbox."""
        self.sent_log.append(notification)
        self.mac.notify(notification.title, notification.body)
        if not self.telegram:
            return
        payload = {
            "title": notification.title,
            "body": notification.body,
            "photos": notification.photos[:10],
            "created_at": iso(self.clock.now()),
        }
        try:
            self._deliver(payload)
        except TelegramError as exc:
            log.warning("Telegram chưa gửi được, đưa vào hàng đợi: %s", exc)
            kind = "message" if not payload["photos"] else ("photo" if len(payload["photos"]) == 1 else "media_group")
            self.state.outbox_add(kind, payload, iso(self.clock.now() + timedelta(seconds=BACKOFF_SECONDS[0])))
        else:
            self._report_expired()

    def _deliver(self, payload: dict[str, Any]) -> None:
        assert self.telegram
        text = f"{payload['title']}\n{payload['body']}".strip()
        photos = [self.data_dir / p for p in payload.get("photos") or [] if (self.data_dir / p).exists()]
        if not photos:
            self.telegram.send_message(text)
        elif len(photos) == 1:
            self.telegram.send_photo(photos[0], text)
        else:
            self.telegram.send_media_group(photos, text)

    # ------------------------------------------------------------ outbox

    def flush_outbox(self) -> None:
        if not self.telegram:
            return
        now = self.clock.now()
        delivered = False
        for row in self.state.outbox_due(iso(now)):
            payload = row["payload"]
            created = parse_iso(payload.get("created_at") or iso(now))
            if now - created >= OUTBOX_TTL:
                self.state.outbox_update(row["id"], attempts=row["attempts"], next_attempt_at=iso(now), status="expired")
                continue
            try:
                self._deliver(payload)
            except TelegramError as exc:
                attempts = row["attempts"] + 1
                delay = BACKOFF_SECONDS[min(attempts, len(BACKOFF_SECONDS) - 1)]
                self.state.outbox_update(
                    row["id"],
                    attempts=attempts,
                    next_attempt_at=iso(now + timedelta(seconds=delay)),
                    status="pending",
                )
                log.info("Telegram vẫn lỗi (%s), thử lại sau %d giây", exc, delay)
                break  # mạng hoặc Telegram đang lỗi: để các tin còn lại cho lượt sau
            else:
                self.state.outbox_update(row["id"], attempts=row["attempts"] + 1, next_attempt_at=iso(now), status="sent")
                delivered = True
        self.state.outbox_purge_sent()
        if delivered:
            self._report_expired()

    def _report_expired(self) -> None:
        """Gộp các tin quá 24 giờ thành 1 tin khi Telegram gửi lại được (FR-016)."""
        expired = self.state.outbox_expired()
        if not expired or not self.telegram:
            return
        times = sorted(parse_iso(r["payload"].get("created_at")) for r in expired if r["payload"].get("created_at"))
        if times:
            span = f"từ {hm(times[0])} đến {hm(times[-1])} ({times[-1].strftime('%d/%m')})"
        else:
            span = ""
        text = (
            f"⚠️ {len(expired)} thông báo {span} chưa gửi được qua Telegram\n"
            "Đã hiện trên macOS; chi tiết trong data/events.jsonl"
        )
        try:
            self.telegram.send_message(text.replace("  ", " "))
        except TelegramError:
            return
        self.state.outbox_delete([r["id"] for r in expired])


# ---------------------------------------------------------------- tin cũ trong hàng đợi (005 §5)

LEGACY_DETECTION_PREFIXES = ("☀️ Tổng kết", "📥 Trong lúc Mac tắt")
LEGACY_DETECTION_LABELS = ("Phát hiện chuyển động", "Vượt đường kẻ", "Xâm nhập vùng", "phát hiện người")


def is_legacy_detection(payload: dict[str, Any]) -> bool:
    """Tin phát hiện người/chuyển động hoặc tổng kết số người do bản cũ xếp hàng chờ gửi Telegram."""
    title = str(payload.get("title") or "")
    if title.startswith(LEGACY_DETECTION_PREFIXES):
        return True
    return title.startswith("🚨") and any(label in title for label in LEGACY_DETECTION_LABELS)


def purge_legacy_detection(state: StateDB) -> int:
    """Bỏ các tin phát hiện người còn chờ gửi từ bản trước; tin camera offline, thẻ nhớ, lỗi API giữ nguyên."""
    ids = [row["id"] for row in state.outbox_pending() if is_legacy_detection(row["payload"])]
    if ids:
        state.outbox_delete(ids)
        log.info("Bỏ %d tin phát hiện người cũ còn chờ gửi Telegram (bản mới chỉ báo tải video)", len(ids))
    return len(ids)


# ---------------------------------------------------------------- gộp tin bất thường (FR-015)


@dataclass
class _Group:
    window_end: datetime
    records: list[dict[str, Any]] = field(default_factory=list)


class AbnormalGrouper:
    """Theo từng camera: tin bất thường đầu tiên gửi ngay; các sự kiện sau trong `group_seconds` gộp thành 1 tin."""

    def __init__(self, dispatcher: Dispatcher, clock: Clock, group_seconds: int) -> None:
        self.dispatcher = dispatcher
        self.clock = clock
        self.group_seconds = group_seconds
        self._groups: dict[str, _Group] = {}

    def on_abnormal(self, record: dict[str, Any], notification: Notification) -> None:
        now = self.clock.now()
        camera = record["camera"]
        group = self._groups.get(camera)
        if group and now < group.window_end:
            group.records.append(record)
            return
        if group and group.records:
            self._send_group(camera, group)
        self.dispatcher.send(notification)
        self._groups[camera] = _Group(window_end=now + timedelta(seconds=self.group_seconds))

    def flush(self) -> None:
        now = self.clock.now()
        for camera, group in list(self._groups.items()):
            if now >= group.window_end:
                if group.records:
                    self._send_group(camera, group)
                del self._groups[camera]

    def _send_group(self, camera: str, group: _Group) -> None:
        from ezviz_monitor.monitor.alarms import event_label  # tránh import vòng

        records = sorted(group.records, key=lambda r: r["timestamp"])
        first, last = parse_iso(records[0]["timestamp"]), parse_iso(records[-1]["timestamp"])
        minutes = max(1, round((last - first).total_seconds() / 60))
        counts = Counter(event_label(r.get("event_type"), r.get("event_name", "")) for r in records)
        body = ", ".join(f"{label} ×{n}" for label, n in counts.most_common())
        photos = [r["image"] for r in records if r.get("image_status") == "ok" and r.get("image")][:10]
        self.dispatcher.send(
            Notification(
                title=f"🚨 {camera} · thêm {len(records)} sự kiện trong {minutes} phút ({hm(first)}–{hm(last)})",
                body=body,
                photos=photos,
            )
        )
        group.records = []
