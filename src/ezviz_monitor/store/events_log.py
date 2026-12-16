"""Ghi `data/events.jsonl` (R10, FR-018, FR-021). Với mỗi `id`, dòng cuối là trạng thái hiện tại."""

from __future__ import annotations

import json
import logging
import os
import threading
import uuid
from datetime import datetime
from pathlib import Path
from typing import Any, Callable, Iterator

from ezviz_monitor.clock import date_str, iso

log = logging.getLogger(__name__)

TYPES = {"event", "scheduled", "video_clip", "status", "coverage"}
WINDOWS = {"customer_count", "after_hours"}
SOURCES = {"catchup", "live", "daily_job", "manual"}
IMAGE_STATUSES = {"ok", "missing", "failed", "encrypted"}
CLIP_STATUSES = {"ok", "failed", "encrypted"}
STATUS_KINDS = {"online", "offline", "sd_ok", "sd_error", "no_sd", "removed_from_account", "capture_skipped"}
ABNORMAL_STATUS_KINDS = {"offline", "sd_error", "no_sd"}
GAP_REASONS = {"mac_off_no_snapshots", "beyond_cloud_retention", "camera_offline", "playback_unavailable"}

REQUIRED_BY_TYPE = {
    "event": ("event_type", "event_name", "image", "image_status"),
    "scheduled": ("image", "image_status"),
    "video_clip": ("clip", "clip_start", "clip_end", "duration_s", "alarm_ids", "clip_status"),
    "status": ("status_kind",),
    "coverage": (
        "open_start",
        "open_end",
        "events_count",
        "person_events_count",
        "clips_count",
        "clips_total_s",
        "scheduled_count",
        "gaps",
    ),
}


class RecordError(ValueError):
    pass


def status_abnormal(status_kind: str, window: str) -> bool:
    """`Record.abnormal` của bản ghi `status` (data-model.md §4, FR-039)."""
    return window == "after_hours" and status_kind in ABNORMAL_STATUS_KINDS


def build_record(
    *,
    type: str,
    camera: str,
    device_serial: str,
    when: datetime,
    window: str,
    abnormal: bool,
    source: str,
    camera_online: bool | None,
    id: str | None = None,
    **extra: Any,
) -> dict[str, Any]:
    """Tạo một bản ghi theo data-model.md §4 và kiểm tra trường bắt buộc, enum."""
    if type not in TYPES:
        raise RecordError(f"type không hợp lệ: {type}")
    if window not in WINDOWS:
        raise RecordError(f"window không hợp lệ: {window}")
    if source not in SOURCES:
        raise RecordError(f"source không hợp lệ: {source}")
    if when.tzinfo is None:
        raise RecordError("timestamp phải có múi giờ")
    record: dict[str, Any] = {
        "id": id or str(uuid.uuid4()),
        "type": type,
        "camera": camera,
        "device_serial": device_serial,
        "timestamp": iso(when),
        "date": date_str(when),
        "window": window,
        "abnormal": bool(abnormal),
        "source": source,
        "camera_online": camera_online,
    }
    record.update(extra)
    missing = [k for k in REQUIRED_BY_TYPE[type] if k not in record]
    if missing:
        raise RecordError(f"bản ghi {type} thiếu trường: {', '.join(missing)}")
    if "image_status" in record and record["image_status"] not in IMAGE_STATUSES:
        raise RecordError(f"image_status không hợp lệ: {record['image_status']}")
    if "clip_status" in record and record["clip_status"] not in CLIP_STATUSES:
        raise RecordError(f"clip_status không hợp lệ: {record['clip_status']}")
    if "status_kind" in record and record["status_kind"] not in STATUS_KINDS:
        raise RecordError(f"status_kind không hợp lệ: {record['status_kind']}")
    if record.get("image_status") == "ok" and not record.get("image"):
        raise RecordError("image_status = ok nhưng không có image")
    if record.get("clip_status") == "ok" and not record.get("clip"):
        raise RecordError("clip_status = ok nhưng không có clip")
    if type == "video_clip" and window != "customer_count":
        raise RecordError("video_clip chỉ có trong giờ mở cửa")
    return record


class EventsLog:
    def __init__(self, path: Path) -> None:
        self.path = path
        self._lock = threading.Lock()
        self._latest: dict[str, dict[str, Any]] = {}
        path.parent.mkdir(parents=True, exist_ok=True)
        self._repair_tail()
        self._build_index()

    # ------------------------------------------------------------ mở file

    def _repair_tail(self) -> None:
        """Cắt dòng cuối ghi dở (không có '\\n' hoặc JSON hỏng) do tiến trình bị dừng giữa chừng."""
        if not self.path.exists() or self.path.stat().st_size == 0:
            return
        with open(self.path, "rb+") as fh:
            data = fh.read()
            if data.endswith(b"\n"):
                return
            cut = data.rfind(b"\n") + 1
            log.warning("events.jsonl: bỏ dòng cuối ghi dở (%d byte)", len(data) - cut)
            fh.truncate(cut)

    def _build_index(self) -> None:
        self._latest.clear()
        for _, record in self._iter_file():
            if isinstance(record, dict) and "id" in record:
                self._latest[record["id"]] = record

    def _iter_file(self) -> Iterator[tuple[int, Any]]:
        if not self.path.exists():
            return
        with open(self.path, encoding="utf-8") as fh:
            for lineno, line in enumerate(fh, start=1):
                line = line.strip()
                if not line:
                    continue
                try:
                    yield lineno, json.loads(line)
                except json.JSONDecodeError:
                    log.warning("events.jsonl dòng %d không phải JSON", lineno)

    # ------------------------------------------------------------ đọc

    def has_id(self, record_id: str) -> bool:
        with self._lock:
            return record_id in self._latest

    def latest(self, record_id: str) -> dict[str, Any] | None:
        with self._lock:
            record = self._latest.get(record_id)
            return dict(record) if record else None

    def read_latest(self) -> dict[str, dict[str, Any]]:
        """Dòng cuối của mỗi `id`."""
        with self._lock:
            return {k: dict(v) for k, v in self._latest.items()}

    def records(self) -> list[dict[str, Any]]:
        return list(self.read_latest().values())

    # ------------------------------------------------------------ ghi

    def append(self, record: dict[str, Any]) -> None:
        line = (json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
        with self._lock:
            with open(self.path, "ab") as fh:
                fh.write(line)
                fh.flush()
                os.fsync(fh.fileno())
            self._latest[record["id"]] = record

    def rewrite(self, keep: Callable[[dict[str, Any]], bool] | None = None) -> int:
        """Ghi lại file (chỉ dùng khi dọn dữ liệu): giữ các dòng thoả `keep`, thứ tự không đổi.

        Trả về số dòng bị bỏ.
        """
        with self._lock:
            kept: list[str] = []
            dropped = 0
            for _, record in self._iter_file():
                if keep is None or keep(record):
                    kept.append(json.dumps(record, ensure_ascii=False, separators=(",", ":")))
                else:
                    dropped += 1
            tmp = self.path.with_name(self.path.name + ".tmp")
            with open(tmp, "w", encoding="utf-8") as fh:
                for line in kept:
                    fh.write(line + "\n")
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp, self.path)
            self._latest.clear()
        self._build_index()
        return dropped
