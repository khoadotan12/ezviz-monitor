"""Số liệu cho dashboard (002 US3): dùng chung cho `serve` (message `state`) và `status --json`."""

from __future__ import annotations

import json
import shutil
import os
import time as _time
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any

from ezviz_monitor.clock import Clock, date_str, iso, parse_iso
from ezviz_monitor.config import Config
from ezviz_monitor.monitor.closed_days import ClosedDays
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
    latest: dict[str, dict[str, Any]] = {}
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
                    latest[r["id"]] = r
    rows = list(latest.values())
    return {
        "snapshots": sum(1 for r in rows if r.get("type") == "scheduled" and r.get("image_status") == "ok"),
        "events": sum(1 for r in rows if r.get("type") == "event"),
        "business_events": sum(1 for r in rows if r.get("type") == "event" and r.get("window") == "customer_count"),
        "clips": sum(1 for r in rows if r.get("type") == "video_clip" and r.get("clip_status") == "ok"),
        "abnormal": sum(1 for r in rows if r.get("abnormal") is True),
    }


def media_counts(data_dir: Path, today: date, retention_days: int) -> dict[str, Any]:
    """Số file ảnh và video thẻ nhớ: hôm nay, tổng, và của các ngày app sẽ hỏi dọn vào ngày mai (007, 008)."""
    from ezviz_monitor.monitor.media_retention import media_day, target_day

    doomed = target_day(today + timedelta(days=1), retention_days)
    asked = {doomed}
    out: dict[str, Any] = {"delete_date": date_str(doomed)}
    for root in ("snapshots", "playback"):
        days = []
        for _current, dirs, files in os.walk(data_dir / root):
            dirs[:] = [d for d in dirs if not d.startswith(".")]  # thư mục tạm .download-*
            days += [d for d in (media_day(root, name) for name in files) if d is not None]
        out[f"{root}_today"] = days.count(today)
        out[f"{root}_total"] = len(days)
        out[f"{root}_delete_tomorrow"] = sum(1 for d in days if d <= doomed)
        asked |= {d for d in days if d <= doomed}
    out["delete_days"] = [date_str(d) for d in sorted(asked)]
    return out


def sd_text(st: dict[str, Any]) -> str:
    """Trạng thái thẻ nhớ để hiện; API không trả dung lượng thẻ (R4)."""
    from ezviz_monitor.monitor.health import SD_STATE_TEXT, sd_kind

    if st.get("disk_ok") is None:
        return "chưa kiểm tra"
    kind = sd_kind(int(st.get("disk_num") or 0), str(st.get("disk_state") or ""))
    if kind == "no_sd":
        return "không có thẻ"
    if kind == "sd_error":
        codes = {SD_STATE_TEXT.get(ch, ch) for ch in str(st.get("disk_state") or "") if ch not in "0-"}
        return "lỗi: " + ", ".join(sorted(codes))
    return "bình thường"


def disk_free_gb(path: Path) -> float | None:
    while not path.exists() and path != path.parent:
        path = path.parent
    try:
        return round(shutil.disk_usage(path).free / 1024**3, 1)
    except OSError:
        return None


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


def clip_progress(config: Config, state: StateDB | None) -> dict[str, Any] | None:
    """Tiến độ cắt clip của ngày gần nhất (T083): cho `status` và app."""
    door = config.door_camera
    if state is None or door is None:
        return None
    jobs = [j for j in state.day_jobs() if j["camera"] == door.name]
    if not jobs:
        return None
    j = jobs[-1]
    return {
        "date": j["date"], "camera": j["camera"], "status": j["clips_status"], "done": int(j["clips_done"] or 0),
        "total": int(j["clips_total"] or 0), "fallback_reason": j["fallback_reason"],
        "attempts": int(j["attempts"] or 0), "summary_sent": bool(j["summary_sent_at"]),
    }


def build_state(config: Config, clock: Clock, state: StateDB | None, snapshots: Any = None,
                started_at: datetime | None = None, playback: Any = None,
                cleanup: Any = None) -> dict[str, Any]:
    from ezviz_monitor.monitor.auto_playback import playback_status

    now = clock.now()
    closed = ClosedDays(state, clock) if state else None
    modes = Modes(config, closed.is_closed) if closed else Modes(config)
    auto = playback_status(config, state, clock, playback, modes.is_closed)
    cams: list[dict[str, Any]] = []
    next_any: datetime | None = None
    last_sync: str | None = state.latest_poll_at() if state else None
    for cam in config.cameras:
        st = state.get_camera_state(cam.serial) if state else {}
        interval = cam.snapshot_interval(config.schedule)
        next_at = snapshots.next_capture_at(cam) if snapshots else None
        if next_at and (next_any is None or next_at < next_any):
            next_any = next_at
        image = st.get("last_capture_image")
        if not image or not (config.data_dir / image).is_file():
            # Ảnh cũ đã bị dọn (ngày N-4): dùng ảnh mới nhất còn lại.
            image = latest_snapshot(config.data_dir, cam.name)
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
            "sd": sd_text(st) if state else None,
            "auto_playback": auto.get(cam.name),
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
        "closed_today": modes.is_closed(now.date()),
        "closed_days": closed.upcoming() if closed else [],
        "open_start": f"{config.schedule.open_start:%H:%M}",
        "open_end": f"{config.schedule.open_end:%H:%M}",
        "timezone": tz_name(clock.tz),
        "last_sync_at": last_sync,
        "next_capture_at": _iso_or_none(next_any),
        "today": {"date": date_str(now), **today_counts(config.data_dir, date_str(now))},
        "media": media_counts(config.data_dir, now.date(), config.media_retention_days),
        "cleanup_prompt": cleanup.payload() if cleanup else None,
        "storage_bytes": storage_bytes(config.data_dir) if config.data_dir.exists() else 0,
        "data_dir": str(config.data_dir),
        "cameras": cams,
        "clips": clip_progress(config, state),
        "disk_free_gb": disk_free_gb(config.data_dir),
        "media_retention_days": config.media_retention_days,
    }
