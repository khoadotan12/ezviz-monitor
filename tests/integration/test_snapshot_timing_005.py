"""005 §3: Chụp ngay thành công dời lượt định kỳ kế tiếp của đúng camera đó; lỗi thì giữ nguyên lịch."""

from __future__ import annotations

from pathlib import Path

import pytest

from ezviz_monitor.monitor.snapshots import SnapshotError
from tests.conftest import FakeCloud, read_events


def h3c_every_5_minutes(project: Path) -> None:
    cfg = project / "config.toml"
    text = cfg.read_text(encoding="utf-8").replace('open_end = "12:00"', 'open_end = "13:30"')
    text = text.replace('serial = "SERIALH3C"', 'serial = "SERIALH3C"\nsnapshot_seconds = 300')
    cfg.write_text(text, encoding="utf-8")


def h3c_shots(project: Path) -> list[str]:
    return [r["timestamp"][11:19] for r in read_events(project) if r["type"] == "scheduled" and r["camera"] == "H3C"]


def test_manual_success_moves_next_capture(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    h3c_every_5_minutes(project)
    clock.set("2026-12-15T09:00:00")
    app = make_app(register=False)
    app.snapshots.tick()  # lượt định kỳ 09:00:00 → kế tiếp 09:05:00
    h3c = app.config.camera("H3C")
    c6n = app.config.camera("C6N")
    c6n_next = app.snapshots.next_capture_at(c6n)
    clock.set("2026-12-15T09:03:20")
    app.snapshots.capture(h3c, source="manual")
    assert app.snapshots.next_capture_at(h3c).strftime("%H:%M:%S") == "09:08:20"
    assert app.snapshots.next_capture_at(c6n) >= c6n_next  # camera khác không bị dời
    clock.set("2026-12-15T09:05:00")
    app.snapshots.tick()
    assert h3c_shots(project) == ["09:00:00", "09:03:20"]  # không chụp trùng lúc 09:05
    clock.set("2026-12-15T09:08:20")
    app.snapshots.tick()
    assert h3c_shots(project)[-1] == "09:08:20"


def test_failed_manual_keeps_schedule(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    h3c_every_5_minutes(project)
    clock.set("2026-12-15T09:00:00")
    app = make_app(register=False)
    app.snapshots.tick()
    h3c = app.config.camera("H3C")
    cloud.next_codes["/api/lapp/device/capture"] = ["20007"]
    clock.set("2026-12-15T09:03:20")
    with pytest.raises(SnapshotError):
        app.snapshots.capture(h3c, source="manual")
    assert app.snapshots.next_capture_at(h3c).strftime("%H:%M:%S") == "09:05:00"


def test_manual_near_closing_shows_next_morning(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    h3c_every_5_minutes(project)
    clock.set("2026-12-15T13:28:00")
    app = make_app(register=False)
    h3c = app.config.camera("H3C")
    app.snapshots.capture(h3c, source="manual")
    assert app.snapshots.next_capture_at(h3c).isoformat() == "2026-12-16T06:00:00+07:00"


def test_schedule_survives_restart(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    h3c_every_5_minutes(project)
    clock.set("2026-12-15T09:03:20")
    first = make_app(register=False)
    first.snapshots.capture(first.config.camera("H3C"), source="manual")
    clock.set("2026-12-15T09:04:00")
    again = make_app(register=False)  # khởi động lại / thức dậy: lịch dựng lại từ state DB
    assert again.snapshots.next_capture_at(again.config.camera("H3C")).strftime("%H:%M:%S") == "09:08:20"
    again.snapshots.tick()
    assert h3c_shots(project) == ["09:03:20"]


def test_disabled_camera_cannot_be_captured(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    cfg = project / "config.toml"
    cfg.write_text(cfg.read_text().replace('serial = "SERIALH3C"', 'serial = "SERIALH3C"\nenabled = false'))
    app = make_app(register=False)
    with pytest.raises(SnapshotError, match="tắt giám sát"):
        app.snapshots.capture(app.config.camera("H3C"), source="manual")
