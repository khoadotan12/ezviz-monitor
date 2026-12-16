"""T058: trong giờ mở cửa không báo từng lượt (US3 kịch bản 2)."""

from __future__ import annotations

from pathlib import Path

from tests.conftest import FakeCloud, MacRecorder
from tests.integration.helpers import events, run_for, start


def test_door_event_during_opening_hours(make_app, cloud: FakeCloud, clock, mac: MacRecorder, project: Path) -> None:
    clock.set("2026-12-15T08:14:00")
    app = make_app()
    start(app)
    cloud.add_alarm("SERIALC6N", "2026-12-15T08:15:00", alarm_type=10010, name="Human detection")
    clock.set("2026-12-15T08:15:01")
    run_for(app, clock, 120)
    assert [t for t in mac.titles if t.startswith(("🚨", "📥"))] == []
    assert [m for m in cloud.telegram_methods() if m.startswith("send")] == []
    record = events(project)[0]
    assert record["window"] == "customer_count" and record["abnormal"] is False
    assert record["image_status"] == "ok"  # ảnh vẫn được lưu để đếm khách
