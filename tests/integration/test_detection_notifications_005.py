"""005 §5: phát hiện người/chuyển động vẫn được lưu nhưng không gửi thông báo; cảnh báo vận hành giữ nguyên."""

from __future__ import annotations

from pathlib import Path

from ezviz_monitor.notify.dispatcher import Notification, purge_legacy_detection
from tests.conftest import FakeCloud, MacRecorder
from tests.integration.helpers import events, run_for, start


def test_motion_after_hours_is_stored_not_notified(make_app, cloud: FakeCloud, clock, mac: MacRecorder,
                                                   project: Path) -> None:
    clock.set("2026-12-15T22:29:00")
    app = make_app()
    start(app)
    cloud.add_alarm("SERIALH3C", "2026-12-15T22:30:00", alarm_type=10002, name="Motion detection")
    cloud.add_alarm("SERIALC6N", "2026-12-15T22:30:05", alarm_type=10099, name="Human body detection")
    cloud.add_alarm("SERIALC6N", "2026-12-15T22:30:10", alarm_type=10010, name="Che ống kính")
    clock.set("2026-12-15T22:30:30")
    run_for(app, clock, 120)
    assert len(events(project)) == 3 and all(r["abnormal"] for r in events(project))
    assert [t for t in mac.titles if t.startswith("🚨")] == ["🚨 C6N · Che ống kính"]
    assert not any("chuyển động" in t.lower() or "người" in t.lower() for t in cloud.telegram_texts())


def test_catchup_with_only_detections_sends_nothing(make_app, cloud: FakeCloud, clock, mac: MacRecorder,
                                                    project: Path) -> None:
    clock.set("2026-12-15T21:00:00")
    first = make_app()
    start(first)
    cloud.add_alarm("SERIALH3C", "2026-12-15T22:10:00", alarm_type=10002, name="Motion detection")
    cloud.add_alarm("SERIALH3C", "2026-12-16T08:10:00", alarm_type=10002, name="Motion detection")
    clock.set("2026-12-16T09:00:00")
    again = make_app()
    start(again)
    assert len(events(project)) == 2
    assert not [t for t in mac.titles if t.startswith("📥")]


def test_unknown_alarm_types_are_not_treated_as_people(make_app, clock) -> None:
    app = make_app(register=False)
    assert app.config.customer.person_alarm_types == "all"
    assert app.modes.is_detection(10002) and app.modes.is_detection(10099, "PIR alarm")
    assert not app.modes.is_detection(10010, "Che ống kính")
    assert not app.modes.is_detection(None, "")


def test_queued_legacy_person_alerts_are_dropped(make_app, clock) -> None:
    app = make_app(register=False)
    for title in ("🚨 H3C · Phát hiện chuyển động", "☀️ Tổng kết 06:00–12:00 · 15/12/2026",
                  "📥 Trong lúc Mac tắt (21:00 15/12 → 09:00 16/12):", "⚠️ C6N offline", "🚨 C6N · Che ống kính"):
        app.state.outbox_add("message", {"title": title, "body": "", "photos": []}, "2026-12-15T22:00:00+07:00")
    assert purge_legacy_detection(app.state) == 3
    assert sorted(r["payload"]["title"] for r in app.state.outbox_pending()) == ["⚠️ C6N offline",
                                                                                "🚨 C6N · Che ống kính"]
    assert isinstance(Notification("x"), Notification)
