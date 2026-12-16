"""T057: ngoài giờ — báo ngay, gộp tin, poll sau bắt kịp, mất mạng lâu (US3 kịch bản 1, 7; SC-002; FR-002)."""

from __future__ import annotations

from datetime import timedelta
from pathlib import Path

from tests.conftest import FakeCloud, MacRecorder
from tests.integration.helpers import events, run_for, start


def test_event_after_hours_notified_with_photo(make_app, cloud: FakeCloud, clock, mac: MacRecorder,
                                               project: Path) -> None:
    clock.set("2026-12-15T22:29:00")
    app = make_app()
    start(app)
    cloud.add_alarm("SERIALH3C", "2026-12-15T22:30:00")
    clock.set("2026-12-15T22:30:01")
    run_for(app, clock, 60)
    alerts = [t for t in mac.titles if t.startswith("🚨")]
    assert alerts == ["🚨 H3C · Phát hiện chuyển động"]
    assert cloud.telegram_methods().count("sendPhoto") == 1
    record = events(project)[0]
    assert record["abnormal"] is True and record["window"] == "after_hours" and record["source"] == "live"
    assert record["camera_online"] is True


def test_burst_first_immediate_rest_grouped(make_app, cloud: FakeCloud, clock, mac: MacRecorder) -> None:
    app = make_app()
    start(app)
    base = clock.now()
    for i in range(4):
        cloud.add_alarm("SERIALH3C", base + timedelta(seconds=5 + 12 * i))
    run_for(app, clock, 60)  # poll đầu tiên sau 60 giây thấy cả 4
    alerts = [t for t in mac.titles if t.startswith("🚨")]
    assert alerts == ["🚨 H3C · Phát hiện chuyển động"]
    run_for(app, clock, 70)
    alerts = [t for t in mac.titles if t.startswith("🚨")]
    assert len(alerts) == 2 and "thêm 3 sự kiện" in alerts[1]


def test_first_poll_after_startup_is_normal(make_app, cloud: FakeCloud, clock) -> None:
    app = make_app()
    start(app)
    runs = app.alarms.catchup_runs
    run_for(app, clock, 65)
    assert app.alarms.catchup_runs == runs  # không bị coi là "mất mạng lâu"


def test_network_loss_then_back(make_app, cloud: FakeCloud, clock, mac: MacRecorder, project: Path) -> None:
    app = make_app()
    start(app)
    cloud.network_down = True
    for i in range(3):
        cloud.add_alarm("SERIALH3C", clock.now() + timedelta(minutes=20 + 30 * i))
    run_for(app, clock, 2 * 3600, step=30)  # poll lỗi liên tục 2 giờ
    cloud.network_down = False
    mac.calls.clear()
    run_for(app, clock, 120, step=30)
    rows = events(project)
    assert len(rows) == 3 and all(r["source"] == "catchup" for r in rows)
    assert [t for t in mac.titles if t.startswith("🚨")] == []
    assert len([t for t in mac.titles if t.startswith("📥")]) == 1


def test_rate_limit_alert_once_and_backoff(make_app, cloud: FakeCloud, clock, mac: MacRecorder) -> None:
    app = make_app()
    start(app)
    cloud.next_codes["/api/lapp/alarm/device/list"] = ["10029"] * 3
    calls_before = len(cloud.alarm_requests)
    run_for(app, clock, 10 * 60, step=30)
    alerts = [t for t in mac.titles if "giới hạn lượt gọi" in t]
    assert len(alerts) == 1
    assert len(cloud.alarm_requests) - calls_before < 10  # đã giãn chu kỳ, không gọi mỗi phút
    run_for(app, clock, 20 * 60, step=30)
    assert len([t for t in mac.titles if "hoạt động lại" in t]) == 1
