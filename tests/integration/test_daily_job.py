"""T076: job buổi sáng (US7 kịch bản 2, 4; FR-027, FR-032, FR-040)."""

from __future__ import annotations

from pathlib import Path

from ezviz_monitor.clock import parse_iso
from ezviz_monitor.store.events_log import build_record
from tests.conftest import read_events
from tests.integration.clip_helpers import add_person, add_scheduled


def coverages(project: Path) -> list[dict]:
    return [r for r in read_events(project) if r["type"] == "coverage"]


def summaries(cloud) -> list[str]:
    return [t for t in cloud.telegram_texts() if "Tổng kết" in t]


def new_app(make_app):
    app = make_app(register=False)
    app.daily.threaded = False
    return app


def test_not_before_open_end_plus_delay(make_app, clock, project: Path, cloud) -> None:
    clock.set("2026-12-15T05:00:00")
    app = new_app(make_app)
    add_person(app, "2026-12-15T08:00:00+07:00", "AL1")
    clock.set("2026-12-15T12:14:00")
    app.daily.tick()
    assert coverages(project) == [] and summaries(cloud) == []
    clock.set("2026-12-15T12:15:00")
    app.daily.tick()
    assert len(coverages(project)) == 1 and len(summaries(cloud)) == 1


def test_clips_disabled_falls_back_with_warning(make_app, clock, project: Path, cloud) -> None:
    clock.set("2026-12-15T05:00:00")
    app = new_app(make_app)
    add_person(app, "2026-12-15T08:00:00+07:00", "AL1")
    clock.set("2026-12-15T12:30:00")
    app.daily.tick()
    assert [r for r in read_events(project) if r["type"] == "video_clip"] == []
    [cov] = coverages(project)
    assert cov["clip_fallback_reason"] == "clips_disabled" and cov["person_events_count"] == 1
    job = app.state.get_day_job("2026-12-15", "C6N")
    assert job["clips_status"] == "fallback" and job["fallback_reason"] == "clips_disabled"
    [summary] = summaries(cloud)
    assert "⚠️" in summary and "dùng ảnh sự kiện thay thế" in summary
    # Ngày đã xử lý xong: tick sau không làm lại.
    clock.advance(minutes=40)
    app.daily.tick()
    assert len(coverages(project)) == 1


def test_mac_opened_at_14_after_morning_off(make_app, clock, project: Path, cloud) -> None:
    clock.set("2026-12-15T05:00:00")
    app = new_app(make_app)  # lần chạy đầu: first_run_date = 2026-12-15
    for minute in range(0, 30):  # chỉ có ảnh định kỳ 06:00–06:29, sau đó Mac tắt
        add_scheduled(app, f"2026-12-15T06:{minute:02d}:00+07:00")
    clock.set("2026-12-15T14:00:00")
    app = new_app(make_app)
    app.daily.tick()
    [cov] = coverages(project)
    assert cov["scheduled_count"] == 30
    [gap] = [g for g in cov["gaps"] if g["reason"] == "mac_off_no_snapshots"]
    assert gap["from"].startswith("2026-12-15T06:29") and gap["to"].startswith("2026-12-15T12:00")
    [summary] = summaries(cloud)
    assert "thiếu ảnh định kỳ 06:29–12:00 (Mac tắt)" in summary


def test_camera_offline_gap_not_counted_as_mac_off(make_app, clock, project: Path, cloud) -> None:
    clock.set("2026-12-15T05:00:00")
    app = new_app(make_app)
    for h in range(6, 12):
        for m in range(60):
            if not (h == 9 and m < 30):
                add_scheduled(app, f"2026-12-15T{h:02d}:{m:02d}:00+07:00")
    cam = app.config.camera("C6N")
    for when, kind in (("09:00:00", "offline"), ("09:30:00", "online")):
        t = parse_iso(f"2026-12-15T{when}+07:00")
        app.events.append(build_record(type="status", camera="C6N", device_serial=cam.serial, when=t,
                                       window="customer_count", abnormal=False, source="live",
                                       camera_online=kind == "online", status_kind=kind))
    clock.set("2026-12-15T12:20:00")
    app.daily.tick()
    [cov] = coverages(project)
    assert [g["reason"] for g in cov["gaps"]] == ["camera_offline"]
    assert "Camera từng offline: C6N" in summaries(cloud)[0]


def test_rerun_appends_coverage_without_duplicates_or_resend(make_app, clock, project: Path, cloud) -> None:
    clock.set("2026-12-15T05:00:00")
    app = new_app(make_app)
    add_person(app, "2026-12-15T08:00:00+07:00", "AL1")
    clock.set("2026-12-15T12:30:00")
    app.daily.tick()
    from datetime import date
    app.daily.reset_day(date(2026, 12, 15))
    assert app.state.get_day_job("2026-12-15", "C6N")["attempts"] == 0
    app.daily.tick()
    covs = coverages(project)
    assert len(covs) == 2 and len({c["id"] for c in covs}) == 1
    assert len(summaries(cloud)) == 1


def test_days_before_first_run_and_old_days(make_app, clock, project: Path, cloud) -> None:
    clock.set("2026-12-14T05:00:00")
    app = new_app(make_app)  # first_run_date = 2026-12-14
    add_person(app, "2026-12-13T08:00:00+07:00", "AL0")
    add_person(app, "2026-12-14T08:00:00+07:00", "AL1")
    clock.set("2026-12-15T13:00:00")  # Mac tắt từ hôm qua
    for _ in range(3):
        app.daily.tick()
    ids = {c["id"] for c in coverages(project)}
    assert ids == {"coverage-2026-12-14-C6N", "coverage-2026-12-15-C6N"}  # không có ngày 13
    assert len(summaries(cloud)) == 1  # chỉ tổng kết hôm nay, không gửi dồn ngày cũ
    assert app.state.get_day_job("2026-12-14", "C6N")["summary_sent_at"]


def test_running_at_startup_counts_as_failed_attempt(make_app, clock, project: Path, cloud) -> None:
    clock.set("2026-12-15T05:00:00")
    app = new_app(make_app)
    app.state.upsert_day_job("2026-12-15", "C6N", clips_status="running", attempts=0)
    clock.set("2026-12-15T12:40:00")
    from ezviz_monitor.app import register_jobs

    restarted = make_app(register=False)
    register_jobs(restarted)  # gọi recover()
    job = restarted.state.get_day_job("2026-12-15", "C6N")
    assert job["clips_status"] == "partial" and job["attempts"] == 1
    restarted.daily.threaded = False
    restarted.daily.tick()
    assert restarted.state.get_day_job("2026-12-15", "C6N")["attempts"] == 2


def test_clips_command_runs_now_or_schedules(make_app, clock, project: Path, cloud, monkeypatch, capsys) -> None:
    from ezviz_monitor import cli
    from ezviz_monitor.lock import ProcessLock

    clock.set("2026-12-15T05:00:00")
    app = new_app(make_app)
    add_person(app, "2026-12-15T08:00:00+07:00", "AL1")
    clock.set("2026-12-15T12:30:00")
    monkeypatch.setattr(cli, "SystemClock", lambda: clock)
    # Không có tiến trình nền: chạy ngay.
    assert cli.main(["clips", "--date", "2026-12-15"]) == 0
    assert "0/1 clip · dự phòng: clips_disabled" in capsys.readouterr().out
    assert len(coverages(project)) == 1
    # Có tiến trình nền: chỉ xếp lịch, không tự chạy.
    with ProcessLock(cli.lock_path()):
        assert cli.main(["clips", "--date", "2026-12-15"]) == 0
    assert "xếp lịch" in capsys.readouterr().out
    job = app.state.get_day_job("2026-12-15", "C6N")
    assert job["clips_status"] == "pending" and job["attempts"] == 0
    assert len(coverages(project)) == 1
    assert cli.main(["clips", "--date", "15-12-2026"]) == 2
