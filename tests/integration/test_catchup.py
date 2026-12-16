"""T050: bắt kịp khi mở Mac và khi Mac thức dậy (US2 kịch bản 1, US3 kịch bản 6, FR-002)."""

from __future__ import annotations

from pathlib import Path

from tests.conftest import FakeCloud, MacRecorder
from tests.integration.helpers import events, run_for, start


def _night_events(cloud: FakeCloud) -> None:
    cloud.add_alarm("SERIALC6N", "2026-12-15T23:10:00")
    cloud.add_alarm("SERIALC6N", "2026-12-16T02:14:00")
    cloud.add_alarm("SERIALC6N", "2026-12-16T05:40:00")


def test_catchup_after_mac_off(make_app, cloud: FakeCloud, clock, mac: MacRecorder, project: Path) -> None:
    app = make_app()
    start(app)  # 22:00: tool chạy rồi tắt
    _night_events(cloud)
    clock.set("2026-12-16T07:45:00")
    mac.calls.clear()
    cloud.telegram.clear()
    app2 = make_app()
    start(app2)
    rows = events(project)
    assert len(rows) == 3
    assert all(r["source"] == "catchup" and r["camera_online"] is None for r in rows)
    images = {r["image"] for r in rows}
    assert len(images) == 3 and all((project / "data" / i).exists() for i in images)
    summaries = [t for t in mac.titles if t.startswith("📥")]
    assert len(summaries) == 1 and "22:00 15/12 → 07:45 16/12" in summaries[0]
    assert len([m for m in cloud.telegram_methods() if m.startswith("send")]) == 1
    assert "3 bất thường ngoài giờ (23:10, 02:14, 05:40)" in cloud.telegram_texts()[0]


def test_catchup_after_mac_sleep(make_app, cloud: FakeCloud, clock, mac: MacRecorder, project: Path) -> None:
    app = make_app()
    start(app)
    run_for(app, clock, 120)
    mac.calls.clear()
    cloud.telegram.clear()
    _night_events(cloud)
    clock.set("2026-12-16T07:45:00")  # Mac ngủ 10 giờ trong lúc run đang chạy
    app.scheduler.tick()
    rows = events(project)
    assert len(rows) == 3 and all(r["source"] == "catchup" for r in rows)
    assert [t for t in mac.titles if t.startswith("🚨")] == []  # không có tin riêng cho từng sự kiện
    assert len([t for t in mac.titles if t.startswith("📥")]) == 1
    run_for(app, clock, 180)  # poll chạy lại bình thường, không gửi thêm
    assert len([t for t in mac.titles if t.startswith(("📥", "🚨"))]) == 1
