"""010: ngày quán nghỉ — không chụp định kỳ, không tự tải video, dữ liệu ghi rõ là quán nghỉ."""

from __future__ import annotations

import os
import sqlite3
from datetime import date, datetime
from pathlib import Path

import pytest

from ezviz_monitor.monitor.auto_playback import next_run_at
from ezviz_monitor.monitor.closed_days import ClosedDays, ClosedMedia
from ezviz_monitor.monitor.daily import render_readme
from ezviz_monitor.status_info import build_state
from ezviz_monitor.store.events_log import build_record
from ezviz_monitor.store.state import StateDB
from ezviz_monitor.store.validate import validate
from tests.conftest import read_events
from tests.integration.test_auto_playback import FakeSd, at, enable
from tests.integration.test_serve import run_server, wait_for

TODAY, TOMORROW = "2026-12-15", "2026-12-16"


class HeldExecutor:
    """Giữ việc lại chưa chạy, để thử lúc một khung đang tải dở."""

    def __init__(self) -> None:
        self.work = []

    def submit(self, fn):  # noqa: ANN001, ANN201
        self.work.append(fn)

    def shutdown(self, wait: bool = True, cancel_futures: bool = False) -> None:
        pass


def shots(project: Path) -> list[str]:
    return [r["timestamp"][11:16] for r in read_events(project) if r["type"] == "scheduled"]


def test_closed_from_app_start_means_no_capture_and_no_download(make_app, project: Path, clock) -> None:
    enable(project)
    sd = FakeSd()
    at(clock, "05:00:00")
    make_app(playback_runner=sd).closed.change([TODAY], True)
    at(clock, "10:00:00")  # mở app giữa buổi của ngày nghỉ
    app = make_app(playback_runner=sd)
    for _ in range(3):
        app.snapshots.tick()
        app.auto_playback.tick()
        clock.advance(minutes=30)
    assert shots(project) == [] and sd.calls == [] and app.state.playback_jobs() == []
    state = build_state(app.config, clock, app.state, app.snapshots, playback=app.auto_playback)
    assert state["mode"] == "after_hours" and state["closed_today"] is True and state["closed_days"] == [TODAY]
    assert state["next_capture_at"].startswith(f"{TOMORROW}T06:00")
    assert state["cameras"][0]["auto_playback"]["next_run_at"].startswith(f"{TOMORROW}T06:30:08")


def test_manual_capture_still_works_on_closed_day(make_app, project: Path, cloud, clock) -> None:
    at(clock, "09:00:00")
    app = make_app(register=False)
    app.closed.change([TODAY], True)
    record = app.snapshots.capture(app.config.camera("C6N"), source="manual")
    assert record["image_status"] == "ok" and record["window"] == "after_hours"


def test_next_opening_skips_consecutive_closed_days(make_app, project: Path, clock) -> None:
    enable(project)
    at(clock, "14:00:00")
    app = make_app(register=False)
    app.closed.change([TOMORROW, "2026-12-17"], True)
    cam = app.config.camera("C6N")
    assert app.snapshots.next_capture_at(cam).strftime("%d %H:%M") == "18 06:00"
    assert next_run_at(app.config, clock.now(), clock.tz, app.closed.is_closed).strftime("%d %H:%M") == "18 06:30"


def test_closing_midday_stops_running_download_and_reopening_catches_up(make_app, project: Path, clock) -> None:
    enable(project)
    sd, held = FakeSd(), HeldExecutor()
    at(clock, "08:00:30")
    app = make_app(playback_runner=sd, register=False)
    app.auto_playback.executor = held
    app.auto_playback.tick()
    assert len(app.auto_playback.inflight) == 2 and len(app.state.playback_jobs(date=TODAY)) == 8
    app.closed.change([TODAY], True)
    app.auto_playback.tick()
    assert all(j.ctx.stop.is_set() for j in app.auto_playback.inflight.values())
    for work in held.work:
        work()
    app.auto_playback.tick()
    app.auto_playback.tick()
    assert app.auto_playback.inflight == {} and app.state.playback_jobs(date=TODAY) == []
    assert app.state.playback_open_batches() == []
    app.closed.change([TODAY], False)
    app.auto_playback.tick()
    assert len(app.state.playback_jobs(date=TODAY)) == 8 and len(app.auto_playback.inflight) == 2


def test_unfinished_windows_of_open_day_wait_for_next_open_day(make_app, project: Path, clock) -> None:
    enable(project)
    sd, held = FakeSd(), HeldExecutor()
    at(clock, "13:31:00")
    app = make_app(playback_runner=sd, register=False)
    app.auto_playback.executor = held
    app.closed.change([TOMORROW], True)
    app.auto_playback.tick()
    queued = len(app.state.playback_jobs(date=TODAY))
    app.auto_playback.stop(timeout=0.1)
    at(clock, "09:00:00", day=TOMORROW)
    app = make_app(playback_runner=sd, register=False)
    app.auto_playback.tick()
    assert sd.calls == [] and len(app.state.playback_jobs(date=TODAY, status="pending")) == queued
    at(clock, "05:00:00", day="2026-12-17")
    app.auto_playback.tick()
    assert sd.calls and {c[1].date() for c in sd.calls} == {date(2026, 12, 15)}


def test_coverage_says_store_closed_and_is_rewritten_after_change(make_app, project: Path, clock) -> None:
    at(clock, "05:00:00")
    app = make_app(register=False)
    app.daily.threaded = False
    app.closed.change([TODAY], True)
    at(clock, "12:30:00")
    app.daily.tick()
    app.daily.tick()
    cov = [r for r in read_events(project) if r["type"] == "coverage"]
    assert len(cov) == 1 and cov[0]["store_closed"] is True and cov[0]["gaps"] == []
    app.daily.closed_changed(app.closed.change([TODAY], False))
    app.daily.tick()
    last = [r for r in read_events(project) if r["type"] == "coverage"][-1]
    assert last["id"] == cov[0]["id"] and "store_closed" not in last and last["gaps"]


@pytest.mark.parametrize("days, closed", [
    (["2026-12-14"], True), (["2028-01-01"], True), (["15/12/2026"], True), ([], True), ("2026-12-15", True),
    ([TODAY], "yes"), ([TODAY, None], True),
])
def test_invalid_change_changes_nothing(make_app, clock, days, closed) -> None:  # noqa: ANN001
    at(clock, "09:00:00")
    app = make_app(register=False)
    with pytest.raises(ValueError):
        app.closed.change(days, closed)
    assert app.closed.upcoming() == []


def test_past_closed_day_stays_known_but_is_not_upcoming(make_app, clock) -> None:
    at(clock, "09:00:00")
    app = make_app(register=False)
    app.closed.change([TODAY], True)
    at(clock, "09:00:00", day=TOMORROW)
    closed = ClosedDays(app.state, clock)
    assert closed.upcoming() == [] and closed.for_readme() == [TODAY] and closed.is_closed(date(2026, 12, 15))


def test_serve_command_updates_state_and_readme(project: Path, cloud, clock, mac, tmp_path: Path) -> None:
    at(clock, "05:00:00")
    _server, stdin, out, thread, result = run_server(project, cloud, clock, mac, tmp_path)
    try:
        wait_for(out, lambda m: m["type"] == "state" and m["closed_days"] == [])
        stdin.put({"id": "bad", "cmd": "closed_days", "days": ["2026-12-01"], "closed": True})
        assert not wait_for(out, lambda m: m.get("id") == "bad")["ok"]
        stdin.put({"id": "ok", "cmd": "closed_days", "days": [TODAY, TOMORROW], "closed": True})
        assert wait_for(out, lambda m: m.get("id") == "ok")["data"] == {"changed": [TODAY, TOMORROW]}
        wait_for(out, lambda m: m["type"] == "state" and m["closed_today"] and m["closed_days"] == [TODAY, TOMORROW])
        readme = (project / "data" / "README_for_ChatGPT.md").read_text(encoding="utf-8")
        assert f"Ngày quán nghỉ: {TODAY}, {TOMORROW}." in readme
    finally:
        stdin.close_input()
        thread.join(10)
    assert result["rc"] == 0


# ---------------------------------------------------------------- xoá video của ngày nghỉ sau giờ đóng cửa


def saved(project: Path, name: str, when: str) -> Path:
    """File video giả, giờ lưu = `when` (giờ VN)."""
    camera, day = name.split("_")[0], name.split("_")[1]
    path = project / f"data/playback/{camera}/{day[:4]}-{day[4:6]}-{day[6:]}/{name}"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x")
    stamp = datetime.fromisoformat(f"{when}+07:00").timestamp()
    os.utime(path, (stamp, stamp))
    return path


def clearer(app) -> ClosedMedia:  # noqa: ANN001
    return ClosedMedia(app.config, app.state, app.events, app.clock, app.auto_playback,
                       on_cleared=app.daily.closed_changed)


def test_videos_are_deleted_at_closing_time_unless_reopened(make_app, project: Path, clock) -> None:
    enable(project)
    at(clock, "09:00:00")
    app = make_app(register=False)
    old = saved(project, "C6N_20261215_060000-060500.mp4", f"{TODAY}T06:35:00")
    part = saved(project, "H3C_20261215_060000-060212_partial.mp4", f"{TODAY}T08:59:59")
    other_day = saved(project, "C6N_20261214_060000-060500.mp4", f"{TODAY}T08:00:00")
    unknown = saved(project, "C6N_20261215_ghichu.mp4", f"{TODAY}T08:00:00")
    photo = project / f"data/snapshots/C6N/{TODAY}_08-00-00.jpg"
    photo.parent.mkdir(parents=True, exist_ok=True)
    photo.write_bytes(b"x")
    app.closed.change([TODAY], True)
    by_hand = saved(project, "C6N_20261215_100000-100500.mp4", f"{TODAY}T11:00:00")
    at(clock, "13:29:59")
    clearer(app).tick()
    assert old.exists() and part.exists()
    at(clock, "13:30:00")
    clearer(app).tick()
    assert not old.exists() and not part.exists()
    assert by_hand.exists() and other_day.exists() and unknown.exists() and photo.exists()
    late = saved(project, "C6N_20261215_070000-070500.mp4", f"{TODAY}T08:00:00")
    clearer(app).tick()
    assert late.exists(), "mỗi ngày nghỉ chỉ dọn một lần"


def test_reopened_before_closing_time_keeps_videos(make_app, project: Path, clock) -> None:
    enable(project)
    at(clock, "09:00:00")
    app = make_app(register=False)
    video = saved(project, "C6N_20261215_060000-060500.mp4", f"{TODAY}T06:35:00")
    app.closed.change([TODAY], True)
    at(clock, "13:00:00")
    app.closed.change([TODAY], False)
    at(clock, "14:00:00")
    clearer(app).tick()
    assert video.exists()


def test_closing_in_the_evening_deletes_and_reopening_downloads_again(make_app, project: Path, clock) -> None:
    enable(project)
    sd, held = FakeSd(), HeldExecutor()
    at(clock, "20:00:00")
    app = make_app(playback_runner=sd, register=False)
    app.auto_playback.tick()  # tải đủ hoặc đang tải các khung của hôm nay
    app.auto_playback.executor = held
    app.auto_playback.tick()
    video = saved(project, "C6N_20261215_060000-060500.mp4", f"{TODAY}T20:00:00")
    app.closed.change([TODAY], True)
    app.auto_playback.tick()
    clearer(app).tick()
    assert app.auto_playback.downloading(TODAY) and video.exists(), "chờ lượt đang tải dừng hẳn"
    for work in held.work:
        work()
    app.auto_playback.tick()
    clearer(app).tick()
    assert not video.exists() and app.state.playback_jobs(date=TODAY) == []
    app.closed.change([TODAY], False)
    app.auto_playback.tick()
    assert len(app.state.playback_jobs(date=TODAY)) == 30


def test_app_off_at_closing_time_deletes_on_next_run(make_app, project: Path, clock) -> None:
    enable(project)
    at(clock, "09:00:00")
    app = make_app(register=False)
    video = saved(project, "C6N_20261215_060000-060500.mp4", f"{TODAY}T06:35:00")
    app.closed.change([TODAY], True)
    at(clock, "07:00:00", day=TOMORROW)
    app = make_app()
    app.scheduler.tick()
    assert not video.exists()


def test_state_db_without_new_columns_is_upgraded(tmp_path: Path) -> None:
    db = sqlite3.connect(tmp_path / "state.db")
    db.execute("CREATE TABLE closed_day (date TEXT PRIMARY KEY)")
    db.execute("INSERT INTO closed_day VALUES (?)", (TODAY,))
    db.commit()
    db.close()
    state = StateDB(tmp_path / "state.db", today=TODAY)
    assert state.is_closed_day(TODAY) and state.closed_days_to_clear(TODAY) == []
    state.close()


# ---------------------------------------------------------------- ảnh tự chụp của ngày nghỉ, câu cho báo cáo (012)


def photo(app, project: Path, hhmmss: str, kind: str = "scheduled", source: str = "live") -> tuple[Path, str]:  # noqa: ANN001
    when = datetime.fromisoformat(f"{TODAY}T{hhmmss}+07:00")
    rel = f"snapshots/C6N/{TODAY}_{hhmmss.replace(':', '-')}.jpg"
    path = project / "data" / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x")
    os.utime(path, (when.timestamp(), when.timestamp()))
    extra = {"event_type": 10120, "event_name": "Có người"} if kind == "event" else {}
    record = build_record(type=kind, camera="C6N", device_serial="S", when=when, window="customer_count", abnormal=False,
                          source=source, camera_online=True, image=rel, image_status="ok", **extra)
    app.events.append(record)
    return path, record["id"]


def test_automatic_photos_are_deleted_and_report_line_is_written(make_app, project: Path, clock) -> None:
    enable(project)
    at(clock, "09:00:00")
    app = make_app(register=False)
    app.daily.threaded = False
    auto, auto_id = photo(app, project, "07:41:44")
    by_hand, _ = photo(app, project, "07:50:00", source="manual")
    person, _ = photo(app, project, "08:00:00", kind="event")
    app.closed.change([TODAY], True)
    later, _ = photo(app, project, "10:00:00")
    clearer(app).tick()
    assert auto.exists(), "chưa tới giờ đóng cửa"
    at(clock, "14:30:00")
    app.daily.run_day(date.fromisoformat(TODAY), app.config.door_camera)
    clearer(app).tick()
    assert not auto.exists()
    assert by_hand.exists() and person.exists() and later.exists()
    record = app.events.latest(auto_id)
    assert (record["image"], record["image_status"]) == (None, "missing")
    app.daily.tick()  # coverage được ghi lại sau khi dọn
    coverage = app.events.latest(f"coverage-{TODAY}-C6N")
    assert coverage["note"] == "Ngày 15/12/2026 quán đóng cửa, không thống kê khách."
    assert coverage["store_closed"] is True and coverage["scheduled_count"] == 2
    assert validate(project / "data").ok


def test_day_cleared_by_previous_version_still_loses_its_photos(make_app, project: Path, clock) -> None:
    enable(project)
    at(clock, "20:00:00")
    app = make_app(register=False)
    auto, _ = photo(app, project, "07:41:44")
    app.closed.change([TODAY], True)
    app.state.conn.execute("UPDATE closed_day SET videos_cleared = 1")
    at(clock, "11:00:00", day=TOMORROW)
    today_photo = project / f"data/snapshots/C6N/{TOMORROW}_10-00-00.jpg"
    today_photo.write_bytes(b"x")
    clearer(app).tick()
    assert not auto.exists() and today_photo.exists()


def test_chatgpt_readme_requires_a_closed_day_line(make_app, project: Path, clock) -> None:
    at(clock, "09:00:00")
    app = make_app(register=False)
    app.closed.change([TODAY], True)
    text = render_readme(app.config, "Asia/Ho_Chi_Minh", app.closed.for_readme())
    assert f"Ngày quán nghỉ: {TODAY}" in text
    assert "Ngày DD/MM/YYYY: quán đóng cửa, không thống kê khách." in text
