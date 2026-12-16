"""T059: online/offline, camera bị gỡ khỏi tài khoản (US3 kịch bản 4, 5; SC-006; FR-039)."""

from __future__ import annotations

from pathlib import Path

from tests.conftest import FakeCloud, MacRecorder
from tests.integration.helpers import events, run_for, start


def test_offline_then_online(make_app, cloud: FakeCloud, clock, mac: MacRecorder, project: Path) -> None:
    app = make_app()
    start(app)  # trạng thái ban đầu: ghi bản ghi, không báo
    assert [t for t in mac.titles if t.startswith(("📴", "✅"))] == []
    initial = events(project, "status")
    assert {r["status_kind"] for r in initial} == {"online"}
    assert all(r["abnormal"] is False for r in initial)
    cloud.set_online("SERIALC6N", False)
    run_for(app, clock, 5 * 120)  # 5 lần kiểm tra
    offline = [r for r in events(project, "status") if r["status_kind"] == "offline"]
    assert len(offline) == 1 and offline[0]["abnormal"] is True  # 22:00 là ngoài giờ
    assert len([t for t in mac.titles if t.startswith("📴 C6N offline")]) == 1
    cloud.set_online("SERIALC6N", True)
    run_for(app, clock, 240)
    online_back = [t for t in mac.titles if t.startswith("✅ C6N online trở lại")]
    assert len(online_back) == 1 and "mất kết nối" in online_back[0]
    back = [r for r in events(project, "status") if r["status_kind"] == "online" and r["detail"] != "Trạng thái ban đầu"]
    assert len(back) == 1 and back[0]["abnormal"] is False


def test_offline_during_opening_hours_not_abnormal(make_app, cloud: FakeCloud, clock, mac: MacRecorder,
                                                   project: Path) -> None:
    clock.set("2026-12-15T09:00:00")
    app = make_app()
    start(app)
    cloud.set_online("SERIALH3C", False)
    run_for(app, clock, 240)
    offline = [r for r in events(project, "status") if r["status_kind"] == "offline"]
    assert len(offline) == 1 and offline[0]["abnormal"] is False
    assert len([t for t in mac.titles if t.startswith("📴 H3C")]) == 1  # giờ nào cũng báo


def test_camera_removed_from_account(make_app, cloud: FakeCloud, clock, mac: MacRecorder, project: Path) -> None:
    app = make_app()
    start(app)
    cloud.devices = [d for d in cloud.devices if d["deviceSerial"] != "SERIALH3C"]
    run_for(app, clock, 3 * 120)
    assert len([t for t in mac.titles if "H3C không còn trong tài khoản" in t]) == 1
    removed = [r for r in events(project, "status") if r["status_kind"] == "removed_from_account"]
    assert len(removed) == 1 and removed[0]["abnormal"] is False
    before = len([r for r in cloud.alarm_requests if r["deviceSerial"] == "SERIALH3C"])
    run_for(app, clock, 300)
    after = len([r for r in cloud.alarm_requests if r["deviceSerial"] == "SERIALH3C"])
    assert after == before  # ngừng theo dõi camera đó
