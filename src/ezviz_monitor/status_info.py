"""Số liệu cho dashboard (002 US3): dùng chung cho `serve` (message `state`) và `status --json`."""

from __future__ import annotations

import json
import os
import time as _time
from datetime import datetime
from pathlib import Path
from typing import Any

from ezviz_monitor.clock import Clock, date_str, iso, parse_iso
from ezviz_monitor.config import Config
from ezviz_monitor.monitor.daily import tz_name
from ezviz_monitor.monitor.modes import CUSTOMER_COUNT, Modes
from ezviz_monitor.store.state import StateDB

_storage_cache: dict[str, tuple[float, int]] = {}
STORAGE_CACHE_SECONDS = 60


def storage_bytes(data_dir: Path) -> int:
    """Tổng dung lượng thư mục dữ liệu; lưu tạm 60 giây vì phải duyệt cả cây thư mục."""
    key = str(data_dir)
    cached = _storage_cache.get(key)
    if cached and _time.monotonic() - cached[0] < STORAGE_CACHE_SECONDS:
        return cached[1]
    total = 0
    for root, _dirs, files in os.walk(data_dir):
        for name in files:
            try:
                total += os.lstat(os.path.join(root, name)).st_size
            except OSError:
                pass
    _storage_cache[key] = (_time.monotonic(), total)
    return total


def today_counts(data_dir: Path, day: str) -> dict[str, int]:
    """Đếm theo dòng cuối của mỗi `id`: ảnh `scheduled` ok và sự kiện `event` của ngày `day`."""
    path = data_dir / "events.jsonl"
    latest: dict[str, tuple[str, str | None]] = {}
    if path.exists():
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                if f'"{day}"' not in line:
                    continue
                try:
                    r = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if isinstance(r, dict) and r.get("date") == day and isinstance(r.get("id"), str):
                    latest[r["id"]] = (str(r.get("type")), r.get("image_status"))
    snapshots = sum(1 for t, st in latest.values() if t == "scheduled" and st == "ok")
    events = sum(1 for t, _ in latest.values() if t == "event")
    return {"snapshots": snapshots, "events": events}


def latest_snapshot(data_dir: Path, camera: str) -> str | None:
    """Ảnh mới nhất của camera theo tên file (giờ chụp), để hiện khi giám sát đang dừng."""
    folder = data_dir / "snapshots" / camera
    try:
        names = [n for n in os.listdir(folder) if n.endswith(".jpg")]
    except OSError:
        return None
    return f"snapshots/{camera}/{max(names)}" if names else None


def _iso_or_none(value: datetime | None) -> str | None:
    return iso(value) if value else None


def _capture_time(rel: str | None) -> str | None:
    if not rel:
        return None
    stem = Path(rel).stem.split("_")
    if len(stem) < 2:
        return None
    try:
        return datetime.strptime(f"{stem[0]}_{stem[1]}", "%Y-%m-%d_%H-%M-%S").isoformat()
    except ValueError:
        return None


def build_state(config: Config, clock: Clock, state: StateDB | None, snapshots: Any = None,
                started_at: datetime | None = None) -> dict[str, Any]:
    now = clock.now()
    modes = Modes(config)
    cams: list[dict[str, Any]] = []
    next_any: datetime | None = None
    last_sync: str | None = state.latest_poll_at() if state else None
    for cam in config.cameras:
        st = state.get_camera_state(cam.serial) if state else {}
        interval = cam.snapshot_interval(config.schedule)
        next_at = snapshots.next_capture_at(cam) if snapshots else None
        if next_at and (next_any is None or next_at < next_any):
            next_any = next_at
        image = st.get("last_capture_image") or latest_snapshot(config.data_dir, cam.name)
        cams.append({
            "name": cam.name,
            "serial_tail": cam.serial[-4:],
            "model": st.get("model") or None,
            "door": cam.door,
            "door_description": cam.door_description,
            "enabled": cam.enabled,
            "online": None if st.get("online") is None else bool(st.get("online")),
            "missing_from_account": bool(st.get("missing_from_account")),
            "snapshot_seconds": interval,
            "last_capture_at": st.get("last_capture_at") or _capture_time(image),
            "last_capture_image": image,
            "next_capture_at": _iso_or_none(next_at),
            "last_error": st.get("last_capture_error"),
        })
    if last_sync:
        try:
            parse_iso(last_sync)
        except ValueError:
            last_sync = None
    return {
        "type": "state",
        "ts": iso(now),
        "started_at": _iso_or_none(started_at),
        "mode": "business_hours" if modes.window_for(now) == CUSTOMER_COUNT else "after_hours",
        "open_start": f"{config.schedule.open_start:%H:%M}",
        "open_end": f"{config.schedule.open_end:%H:%M}",
        "timezone": tz_name(clock.tz),
        "last_sync_at": last_sync,
        "next_capture_at": _iso_or_none(next_any),
        "today": {"date": date_str(now), **today_counts(config.data_dir, date_str(now))},
        "storage_bytes": storage_bytes(config.data_dir) if config.data_dir.exists() else 0,
        "data_dir": str(config.data_dir),
        "cameras": cams,
    }
