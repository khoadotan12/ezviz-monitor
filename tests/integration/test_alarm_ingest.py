"""T019: nhận sự kiện — khử trùng, thứ tự an toàn, image_status, FR-039a, FR-009."""

from __future__ import annotations

from pathlib import Path

from ezviz_monitor.clock import FakeClock
from tests.conftest import FakeCloud, read_events


def test_dedupe_by_alarm_id(make_app, cloud: FakeCloud, project: Path) -> None:
    app = make_app()
    cloud.add_alarm("SERIALH3C", "2026-12-15T21:30:00")
    cam = app.config.camera("H3C")
    assert len(app.alarms.ingest(cam, "live")) == 1
    assert app.alarms.ingest(cam, "live") == []
    assert len(read_events(project)) == 1


def test_crash_between_append_and_seen_does_not_duplicate(make_app, cloud: FakeCloud, project: Path,
                                                          monkeypatch) -> None:
    app = make_app()
    alarm_id = cloud.add_alarm("SERIALH3C", "2026-12-15T21:30:00")

    def crash(*args, **kwargs):
        raise RuntimeError("tiến trình chết")

    # Chỉ hoàn tác bản vá này; monkeypatch.undo() sẽ gỡ cả biến môi trường cô lập state DB của test.
    with monkeypatch.context() as patch:
        patch.setattr(app.state, "record_seen", crash)
        try:
            app.alarms.ingest(app.config.camera("H3C"), "live")
        except RuntimeError:
            pass
    assert len(read_events(project)) == 1
    app2 = make_app()
    assert app2.alarms.ingest(app2.config.camera("H3C"), "live") == []
    assert len(read_events(project)) == 1
    assert app2.state.is_seen(alarm_id)


def test_image_status_cases(make_app, cloud: FakeCloud, project: Path) -> None:
    app = make_app()
    ok = cloud.add_alarm("SERIALH3C", "2026-12-15T21:00:00")
    missing = cloud.add_alarm("SERIALH3C", "2026-12-15T21:01:00", pic=False)
    failed = cloud.add_alarm("SERIALH3C", "2026-12-15T21:02:00")
    cloud.broken_pics.add(failed)
    encrypted = cloud.add_alarm("SERIALH3C", "2026-12-15T21:03:00", encrypted=True)
    app.alarms.ingest(app.config.camera("H3C"), "live")
    by_id = {r["id"]: r for r in read_events(project)}
    assert by_id[f"ezviz-{ok}"]["image_status"] == "ok"
    assert (project / "data" / by_id[f"ezviz-{ok}"]["image"]).exists()
    assert by_id[f"ezviz-{missing}"]["image_status"] == "missing" and by_id[f"ezviz-{missing}"]["image"] is None
    assert by_id[f"ezviz-{failed}"]["image_status"] == "failed" and by_id[f"ezviz-{failed}"]["image"] is None
    assert by_id[f"ezviz-{encrypted}"]["image_status"] == "encrypted"
    assert len(list((project / "data/snapshots/H3C").iterdir())) == 1  # không lưu ảnh mã hoá


def test_after_hours_non_abnormal_metadata_only(project: Path, make_app, cloud: FakeCloud) -> None:
    text = (project / "config.toml").read_text().replace('alarm_types = "all"', "alarm_types = [10014]")
    (project / "config.toml").write_text(text)
    app = make_app()
    aid = cloud.add_alarm("SERIALH3C", "2026-12-15T21:30:00", alarm_type=10002)
    app.alarms.ingest(app.config.camera("H3C"), "live")
    record = read_events(project)[0]
    assert record["abnormal"] is False and record["window"] == "after_hours"
    assert record["image"] is None
    assert not (project / "data/snapshots/H3C").exists()
    assert app.state.retry_candidates(0) == []  # không thử tải lại
    assert app.state.is_seen(aid)


def test_keeps_original_type_and_name(make_app, cloud: FakeCloud, project: Path, clock: FakeClock) -> None:
    app = make_app()
    cloud.add_alarm("SERIALC6N", "2026-12-15T21:10:00", alarm_type=10010, name="Human detection")
    app.alarms.ingest(app.config.camera("C6N"), "live")
    record = read_events(project)[0]
    assert record["event_type"] == 10010 and record["event_name"] == "Human detection"
    assert record["id"].startswith("ezviz-") and record["timestamp"].endswith("+07:00")
    assert app.state.get_checkpoint("SERIALC6N")["last_poll_at"] == "2026-12-15T22:00:00+07:00"
