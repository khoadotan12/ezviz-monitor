"""T102 (002): ảnh định kỳ và Chụp ngay (001 US4, 002 FR-110/FR-111)."""

from __future__ import annotations

from pathlib import Path

import pytest

from ezviz_monitor.monitor.snapshots import SnapshotError
from tests.conftest import FakeCloud, read_events
from tests.integration.helpers import run_for, start


def scheduled(project: Path, camera: str | None = None) -> list[dict]:
    return [r for r in read_events(project) if r["type"] == "scheduled" and (camera is None or r["camera"] == camera)]


def test_one_hour_of_business_hours(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    clock.set("2026-12-15T08:00:00")
    app = make_app()
    start(app)
    run_for(app, clock, 3600)
    door, other = scheduled(project, "C6N"), scheduled(project, "H3C")
    assert 60 <= len(door) <= 61  # 60 giây một ảnh, tính cả 2 đầu 08:00 và 09:00
    assert len(other) == 5  # 15 phút một ảnh: 08:00, 08:15, 08:30, 08:45, 09:00
    for r in door + other:
        assert r["image_status"] == "ok" and r["source"] == "live" and r["window"] == "customer_count"
        assert (project / "data" / r["image"]).is_file()
        assert r["image"].startswith(f"snapshots/{r['camera']}/2026-12-15_")
    assert len({r["image"] for r in door}) == len(door)


def test_no_snapshots_after_hours(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    clock.set("2026-12-15T11:58:00")
    app = make_app()
    start(app)
    run_for(app, clock, 600)
    stamps = sorted(r["timestamp"] for r in scheduled(project, "C6N"))
    assert stamps and stamps[-1] < "2026-12-15T12:00:00"
    assert app.snapshots.next_capture_at(app.config.camera("C6N")).isoformat().startswith("2026-12-16T06:00")


def test_offline_camera_skipped_and_error_kept(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    clock.set("2026-12-15T08:00:00")
    cloud.set_online("SERIALH3C", False)
    app = make_app()
    start(app)
    run_for(app, clock, 1800)
    assert scheduled(project, "H3C") == []
    assert scheduled(project, "C6N")
    assert "offline" in app.state.get_camera_state("SERIALH3C")["last_capture_error"]
    skipped = [r for r in read_events(project) if r["type"] == "status" and r["status_kind"] == "capture_skipped"]
    assert len(skipped) == 1 and skipped[0]["camera"] == "H3C" and skipped[0]["abnormal"] is False
    assert not [t for t in cloud.telegram_texts() if "capture" in t or "bỏ" in t]


def test_no_snapshots_between_13_and_14(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    clock.set("2026-12-15T13:00:00")
    app = make_app()
    start(app)
    run_for(app, clock, 3600)
    assert scheduled(project) == []


def test_two_captures_of_same_camera_at_least_4_seconds_apart(make_app, cloud: FakeCloud, clock) -> None:
    clock.set("2026-12-15T13:00:00")
    app = make_app(register=False)
    cam = app.config.camera("C6N")
    app.snapshots.capture(cam)
    clock.advance(2)
    with pytest.raises(SnapshotError, match="chờ vài giây"):
        app.snapshots.capture(cam)
    clock.advance(3)
    assert app.snapshots.capture(cam)["image_status"] == "ok"


def test_capture_and_download_errors_do_not_stop_job(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    clock.set("2026-12-15T08:00:00")
    app = make_app()
    start(app)
    before = len(scheduled(project, "C6N"))
    cloud.next_codes["/api/lapp/device/capture"] = ["20008", "20007"]  # chụp quá nhanh, offline
    cloud.broken_pics.add("capture")
    run_for(app, clock, 180)
    cloud.broken_pics.clear()
    run_for(app, clock, 120)
    assert len(scheduled(project, "C6N")) > before
    assert app.state.get_camera_state("SERIALC6N")["last_capture_error"] is None  # lượt sau thành công


def test_disk_full_skips(make_app, cloud: FakeCloud, clock, project: Path, monkeypatch) -> None:
    clock.set("2026-12-15T08:00:00")
    app = make_app(register=False)
    monkeypatch.setattr("ezviz_monitor.monitor.snapshots.shutil.disk_usage",
                        lambda p: type("U", (), {"free": 1024**3})())
    with pytest.raises(SnapshotError, match="ổ đĩa chỉ còn 1.0 GB"):
        app.snapshots.capture(app.config.camera("C6N"))
    assert scheduled(project) == []


def test_no_burst_after_wake(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    clock.set("2026-12-15T06:30:00")
    app = make_app()
    start(app)
    run_for(app, clock, 120)
    count = len(scheduled(project, "C6N"))
    clock.set("2026-12-15T09:30:00")  # Mac ngủ 3 giờ
    app.scheduler.tick()
    assert len(scheduled(project, "C6N")) == count + 1


def test_manual_capture_and_duplicate_names(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    app = make_app(register=False)  # 22:00, ngoài giờ: chụp ngay vẫn được
    cam = app.config.camera("H3C")
    # Ảnh sự kiện đã chiếm tên của giây này → ảnh chụp ngay nhận hậu tố _2.
    taken = app.media.reserve("snapshots", cam.name, clock.now(), "jpg")
    app.media.write_bytes(taken, b"\xff\xd8event")
    second = app.snapshots.capture(cam)
    assert second["source"] == "manual" and second["window"] == "after_hours"
    assert second["image"].endswith("_2.jpg") and second["image"] != app.media.relative(taken)
    st = app.state.get_camera_state("SERIALH3C")
    assert st["last_capture_image"] == second["image"]


def test_per_camera_interval_and_zero_disables(project: Path, make_app, cloud: FakeCloud, clock) -> None:
    text = (project / "config.toml").read_text(encoding="utf-8")
    text = text.replace('name = "H3C"', 'name = "H3C"\nsnapshot_seconds = 0', 1)
    text = text.replace('name = "C6N"', 'name = "C6N"\nsnapshot_seconds = 120', 1)
    (project / "config.toml").write_text(text, encoding="utf-8")
    clock.set("2026-12-15T08:00:00")
    app = make_app()
    start(app)
    run_for(app, clock, 600)
    assert scheduled(project, "H3C") == []
    assert 5 <= len(scheduled(project, "C6N")) <= 6
    assert app.snapshots.next_capture_at(app.config.camera("H3C")) is None
