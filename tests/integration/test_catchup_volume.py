"""T052: khối lượng lớn, lần chạy đầu, tải lại ảnh, Mac tắt > 7 ngày, thức dậy (SC-001, FR-006, FR-002)."""

from __future__ import annotations

from datetime import timedelta
from pathlib import Path

from tests.conftest import FakeCloud, MacRecorder
from tests.integration.helpers import events, start


def test_200_events_over_4_pages(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    for i in range(200):
        cloud.add_alarm("SERIALH3C", clock.now() - timedelta(minutes=5 * i + 1))
    start(make_app())
    assert len(events(project)) == 200
    requests = [r for r in cloud.alarm_requests if r["deviceSerial"] == "SERIALH3C"]
    assert {r["pageStart"] for r in requests} == {"0", "1", "2", "3"}


def test_first_run_fetches_only_24h(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    cloud.add_alarm("SERIALH3C", clock.now() - timedelta(hours=30))
    recent = cloud.add_alarm("SERIALH3C", clock.now() - timedelta(hours=2))
    start(make_app())
    assert [r["id"] for r in events(project)] == [f"ezviz-{recent}"]


def test_failed_image_retried_encrypted_not(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    failed = cloud.add_alarm("SERIALH3C", "2026-12-15T21:00:00")
    encrypted = cloud.add_alarm("SERIALH3C", "2026-12-15T21:10:00", encrypted=True)
    cloud.broken_pics.add(failed)
    app = make_app()
    start(app)
    cloud.broken_pics.clear()
    clock.advance(600)
    calls_before = len(cloud.alarm_requests)
    assert app.alarms.retry_images() == 1
    latest = {r["id"]: r for r in events(project)}
    assert latest[f"ezviz-{failed}"]["image_status"] == "ok"
    assert (project / "data" / latest[f"ezviz-{failed}"]["image"]).exists()
    assert latest[f"ezviz-{encrypted}"]["image_status"] == "encrypted"
    assert app.state.retry_candidates(0) == []
    assert len(cloud.alarm_requests) == calls_before + 1  # chỉ 1 lần gọi cho ảnh failed


def test_mac_off_more_than_7_days(make_app, cloud: FakeCloud, clock, mac: MacRecorder, project: Path,
                                  caplog) -> None:
    start(make_app())
    clock.advance(days=10)
    cloud.add_alarm("SERIALH3C", clock.now() - timedelta(days=1))
    mac.calls.clear()
    start(make_app())
    assert len(events(project)) == 1
    summary = [t for t in cloud.telegram_texts() if "📥" in t][-1]
    assert "cloud chỉ giữ 7 ngày" in summary
    assert any("quá 7 ngày" in r.getMessage() for r in caplog.records)


def test_wake_runs_catchup_without_restart(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    app = make_app()
    start(app)
    runs = app.alarms.catchup_runs
    clock.advance(hours=3)
    cloud.add_alarm("SERIALH3C", clock.now() - timedelta(hours=1))
    app.scheduler.tick()
    assert app.alarms.catchup_runs == runs + 1
    assert events(project)[0]["source"] == "catchup"
