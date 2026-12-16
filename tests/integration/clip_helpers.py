"""Tiện ích cho test clip: thêm sự kiện "người" và bật clip trong config."""

from __future__ import annotations

from datetime import datetime
from pathlib import Path
from typing import Any

from ezviz_monitor.clock import parse_iso
from ezviz_monitor.monitor.alarms import record_id_for
from ezviz_monitor.store.events_log import build_record


def add_person(app: Any, when: str | datetime, alarm_id: str, camera: str = "C6N") -> None:
    t = parse_iso(when) if isinstance(when, str) else when
    cam = app.config.camera(camera)
    app.events.append(build_record(
        id=record_id_for(alarm_id), type="event", camera=cam.name, device_serial=cam.serial, when=t,
        window=app.modes.window_for(t), abnormal=False, source="live", camera_online=True,
        event_type=10002, event_name="Phát hiện người", image=None, image_status="missing",
    ))


def add_scheduled(app: Any, when: str | datetime, camera: str = "C6N") -> None:
    t = parse_iso(when) if isinstance(when, str) else when
    cam = app.config.camera(camera)
    path = app.media.reserve("snapshots", cam.name, t, "jpg")
    rel = app.media.write_bytes(path, b"\xff\xd8jpg")
    app.events.append(build_record(
        type="scheduled", camera=cam.name, device_serial=cam.serial, when=t, window=app.modes.window_for(t),
        abnormal=False, source="live", camera_online=True, image=rel, image_status="ok",
    ))


def enable_clips(project: Path, **extra: Any) -> None:
    config = project / "config.toml"
    text = config.read_text(encoding="utf-8")
    lines = "\n".join(f"{k} = {v if not isinstance(v, bool) else str(v).lower()}" for k, v in extra.items())
    config.write_text(text.replace("[clips]\nenabled = false", f"[clips]\nenabled = true\n{lines}"), encoding="utf-8")
