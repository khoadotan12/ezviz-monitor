"""005 §2, §5: tự tải video thẻ nhớ theo khung 30 phút, tải bù, thử lại, và một tin cho mỗi lượt."""

from __future__ import annotations

from datetime import datetime, timedelta
from pathlib import Path

import pytest

from ezviz_monitor.monitor.auto_playback import SETTLE, day_windows, next_run_at

SEGMENT = timedelta(minutes=5)


def enable(project: Path, h3c_auto: bool = True) -> None:
    cfg = project / "config.toml"
    text = cfg.read_text(encoding="utf-8")
    text = text.replace("auto = false  # test 005 bật riêng", "auto = true")
    text = text.replace('open_end = "12:00"', 'open_end = "13:30"')
    if not h3c_auto:
        text = text.replace('serial = "SERIALH3C"', 'serial = "SERIALH3C"\nauto_playback = false')
    cfg.write_text(text, encoding="utf-8")


class FakeSd:
    """Thay bộ tải thật: ghi lại khung được xin, trả kết quả từng đoạn 5 phút theo kịch bản."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, datetime, datetime]] = []
        self.missing: dict[str, list[tuple[datetime, datetime]]] = {}
        self.errors: list[Exception] = []
        self.existing = False
        self.reason = "Mất kết nối khi tải video."
        self.network_lost = False

    def __call__(self, camera, start, end, folder, ctx):  # noqa: ANN001
        self.calls.append((camera.name, start, end))
        ctx.network_lost = self.network_lost
        if self.errors:
            raise self.errors.pop(0)
        out = []
        a = start
        while a < end:
            b = min(a + SEGMENT, end)
            gaps = [(x, y) for x, y in self.missing.get(camera.name, []) if x < b and y > a]
            out.append(dict(start=a, end=b, ok=not gaps, new=not self.existing and not gaps,
                            missing=[(max(x, a), min(y, b)) for x, y in gaps], reason=self.reason if gaps else ""))
            a = b
        return out


@pytest.fixture
def sd() -> FakeSd:
    return FakeSd()


def at(clock, hhmmss: str, day: str = "2026-12-15") -> None:
    clock.set(f"{day}T{hhmmss}")


def downloads(mac) -> list[str]:
    return [t for t in mac.titles if "video" in t.lower()]


def test_fifteen_windows_with_recording_age_guard(make_app, project: Path, clock, sd: FakeSd, mac) -> None:
    enable(project)
    at(clock, "05:59:00")
    app = make_app(playback_runner=sd)
    windows = day_windows(app.config, clock.now().date(), clock.tz)
    assert len(windows) == 15 and windows[0][0].strftime("%H:%M") == "06:00"
    assert windows[-1][1].strftime("%H:%M") == "13:30"
    for _, end in windows:
        clock.set(end + SETTLE - timedelta(seconds=1))
        app.auto_playback.tick()
        assert not [c for c in sd.calls if c[2] == end], "khung chưa đủ 8 giây không được tải"
        clock.set(end + SETTLE)
        app.auto_playback.tick()
        app.auto_playback.tick()
        assert sorted(c[0] for c in sd.calls if c[2] == end) == ["C6N", "H3C"]
    assert len(sd.calls) == 30
    latest = max(c[2] for c in sd.calls)
    assert latest.strftime("%H:%M") == "13:30"  # không bao giờ xin video sau giờ đóng cửa
    assert all(c[2] <= c[1] + timedelta(minutes=30) for c in sd.calls)
    notes = downloads(mac)
    assert len(notes) == 15
    assert notes[0] == "Đã tải xong video 06:00–06:30 · C6N 6/6 · H3C 6/6"
    assert notes[-1] == "Đã tải xong video 13:00–13:30 · C6N 6/6 · H3C 6/6"
    # Sau giờ đóng cửa: không còn khung nào.
    clock.set("2026-12-15T18:00:00")
    app.auto_playback.tick()
    assert len(sd.calls) == 30


def test_start_at_0912_catches_up_in_one_summary(make_app, project: Path, clock, sd: FakeSd, mac) -> None:
    enable(project)
    at(clock, "09:12:00")
    app = make_app(playback_runner=sd)
    for _ in range(20):
        app.auto_playback.tick()
    assert len(sd.calls) == 12  # 06:00–09:00, 6 khung × 2 camera
    assert max(c[2] for c in sd.calls).strftime("%H:%M") == "09:00"
    assert downloads(mac) == ["Đã tải xong video 06:00–09:00 · C6N 36/36 · H3C 36/36"]
    at(clock, "09:30:07")
    app.auto_playback.tick()
    assert len(sd.calls) == 12
    at(clock, "09:30:08")
    app.auto_playback.tick()
    app.auto_playback.tick()
    assert [c[1].strftime("%H:%M") for c in sd.calls[12:]] == ["09:00", "09:00"]
    assert downloads(mac)[-1] == "Đã tải xong video 09:00–09:30 · C6N 6/6 · H3C 6/6"


def test_late_start_after_closing_downloads_whole_day_once(make_app, project: Path, clock, sd: FakeSd,
                                                           mac) -> None:
    enable(project)
    at(clock, "15:00:00")
    app = make_app(playback_runner=sd)
    for _ in range(40):
        app.auto_playback.tick()
    assert len(sd.calls) == 30
    assert downloads(mac) == ["Đã tải xong video 06:00–13:30 · C6N 90/90 · H3C 90/90"]
    for _ in range(5):
        app.auto_playback.tick()
    assert len(sd.calls) == 30 and len(downloads(mac)) == 1  # tick lặp không tạo bản thứ hai


def test_partial_window_names_missing_range_and_is_not_retried(make_app, project: Path, clock, sd: FakeSd,
                                                               mac) -> None:
    enable(project)
    at(clock, "08:29:00")
    app = make_app(playback_runner=sd)
    for _ in range(10):
        app.auto_playback.tick()
    assert downloads(mac) == ["Đã tải xong video 06:00–08:00 · C6N 24/24 · H3C 24/24"]
    day = clock.now().date()
    gap = (datetime.combine(day, datetime.strptime("08:15", "%H:%M").time(), clock.tz),
           datetime.combine(day, datetime.strptime("08:20", "%H:%M").time(), clock.tz))
    sd.missing["H3C"] = [gap]
    calls_before = len(sd.calls)
    at(clock, "08:30:08")
    app.auto_playback.tick()
    app.auto_playback.tick()
    assert downloads(mac)[-1] == "Video 08:00–08:30 còn thiếu · C6N đủ · H3C thiếu 08:15–08:20"
    job = app.state.playback_job("2026-12-15", "H3C", "08:00")
    assert job["status"] == "partial" and job["segments_ok"] == 5 and job["segments_total"] == 6
    ran = len(sd.calls)
    for _ in range(10):
        clock.advance(60)
        app.auto_playback.tick()
    assert len([c for c in sd.calls[calls_before:] if c[1].strftime("%H:%M") == "08:00"]) == 2
    assert len(sd.calls) == ran  # khoảng thiếu đã hết lượt thử: không tải lại ở mỗi tick
    status = app.auto_playback.live()
    assert status == {}


def test_transient_failure_defers_then_one_summary(make_app, project: Path, clock, sd: FakeSd, mac) -> None:
    enable(project, h3c_auto=False)
    at(clock, "07:00:08")
    app = make_app(playback_runner=sd)
    from ezviz_monitor.playback import PlaybackError

    sd.errors = [PlaybackError("Lỗi kết nối EZVIZ: ConnectError")]
    for _ in range(3):
        app.auto_playback.tick()
    # Khung 06:00–06:30 chạy được, khung 06:30–07:00 hoãn 10 phút: lượt chưa đóng, chưa gửi tin.
    assert downloads(mac) == []
    job = app.state.playback_job("2026-12-15", "C6N", "06:00")
    assert job["status"] == "pending" and job["deferrals"] == 1 and job["next_attempt_at"]
    clock.advance(minutes=5)
    app.auto_playback.tick()
    assert app.state.playback_job("2026-12-15", "C6N", "06:00")["status"] == "pending"
    clock.advance(minutes=6)
    for _ in range(3):
        app.auto_playback.tick()
    assert downloads(mac) == ["Đã tải xong video 06:00–07:00 · C6N 12/12"]


def test_lost_network_never_uses_up_attempts(make_app, project: Path, clock, sd: FakeSd, mac) -> None:
    enable(project, h3c_auto=False)
    at(clock, "06:30:08")
    app = make_app(playback_runner=sd)
    from ezviz_monitor.playback import PlaybackError

    sd.network_lost = True
    sd.errors = [PlaybackError("mất mạng") for _ in range(20)]
    for _ in range(20):  # nhiều hơn hẳn MAX_DEFERRALS
        app.auto_playback.tick()
        clock.advance(61)
    job = app.state.playback_job("2026-12-15", "C6N", "06:00")
    assert len(sd.calls) == 20
    assert job["status"] == "pending" and job["deferrals"] == 0 and "chờ có mạng lại" in job["message"]
    assert downloads(mac) == []
    sd.network_lost = False
    app.auto_playback.tick()
    app.auto_playback.tick()
    assert app.state.playback_job("2026-12-15", "C6N", "06:00")["status"] == "done"
    assert downloads(mac) == ["Đã tải xong video 06:00–06:30 · C6N 6/6"]


def test_network_lost_after_some_segments_resumes_the_rest(make_app, project: Path, clock, sd: FakeSd, mac) -> None:
    enable(project, h3c_auto=False)
    at(clock, "06:30:08")
    app = make_app(playback_runner=sd)
    saved: list[tuple[str, str]] = []
    app.auto_playback.on_saved = lambda camera, day: saved.append((camera, day))
    day = clock.now().date()
    gap = tuple(datetime.combine(day, datetime.strptime(t, "%H:%M").time(), clock.tz) for t in ("06:15", "06:30"))
    sd.missing["C6N"], sd.network_lost = [gap], True
    app.auto_playback.tick()
    job = app.state.playback_job("2026-12-15", "C6N", "06:00")
    assert job["status"] == "pending" and job["deferrals"] == 0 and job["new_files"] == 3
    assert saved == [("C6N", "2026-12-15")] and downloads(mac) == []
    # Có mạng lại nhưng thẻ nhớ thiếu thật: lúc này mới chốt là thiếu.
    sd.network_lost, sd.existing = False, True
    clock.advance(61)
    app.auto_playback.tick()
    app.auto_playback.tick()
    job = app.state.playback_job("2026-12-15", "C6N", "06:00")
    assert job["status"] == "partial" and job["new_files"] == 3
    assert downloads(mac) == ["Video 06:00–06:30 còn thiếu · C6N thiếu 06:15–06:30"]


def test_already_downloaded_window_is_silent(make_app, project: Path, clock, sd: FakeSd, mac) -> None:
    enable(project)
    sd.existing = True  # tải tay trước đó: mọi đoạn "Đã có"
    at(clock, "06:30:08")
    app = make_app(playback_runner=sd)
    app.auto_playback.tick()
    app.auto_playback.tick()
    assert len(sd.calls) == 2 and downloads(mac) == []
    assert app.state.playback_job("2026-12-15", "C6N", "06:00")["status"] == "done"


def test_cancelled_work_resumes_after_restart_without_alert(make_app, project: Path, clock, sd: FakeSd,
                                                            mac) -> None:
    enable(project, h3c_auto=False)
    at(clock, "06:30:08")
    sd.errors = [InterruptedError()]
    app = make_app(playback_runner=sd)
    app.auto_playback.tick()  # Dừng/Thoát giữa chừng: khung quay về hàng đợi, không báo gì
    assert app.state.playback_job("2026-12-15", "C6N", "06:00")["status"] == "pending"
    assert downloads(mac) == []
    # Tiến trình bị giết giữa chừng: dòng còn "running" trong state DB.
    app.state.playback_update("2026-12-15", "C6N", "06:00", status="running")
    app.auto_playback.stop(timeout=1)
    clock.advance(30)
    again = make_app(playback_runner=sd)
    again.auto_playback.start()
    assert again.state.playback_job("2026-12-15", "C6N", "06:00")["status"] == "pending"
    again.auto_playback.tick()
    again.auto_playback.tick()
    assert again.state.playback_job("2026-12-15", "C6N", "06:00")["status"] == "done"
    assert downloads(mac) == ["Đã tải xong video 06:00–06:30 · C6N 6/6"]


def test_opt_out_camera_and_disabled_feature(make_app, project: Path, clock, sd: FakeSd) -> None:
    enable(project, h3c_auto=False)
    at(clock, "06:30:08")
    app = make_app(playback_runner=sd)
    app.auto_playback.tick()
    assert {c[0] for c in sd.calls} == {"C6N"}
    assert next_run_at(app.config, clock.now(), clock.tz).strftime("%H:%M:%S") == "07:00:08"


def test_wake_retries_waiting_window_now(make_app, project: Path, clock, sd: FakeSd) -> None:
    enable(project, h3c_auto=False)
    at(clock, "06:30:08")
    app = make_app(playback_runner=sd)
    app.state.update_camera_state("SERIALC6N", online=0)
    app.auto_playback.tick()
    job = app.state.playback_job("2026-12-15", "C6N", "06:00")
    assert job["status"] == "pending" and job["message"] == "camera đang offline" and not sd.calls
    app.state.update_camera_state("SERIALC6N", online=1)
    clock.advance(60)
    app.auto_playback.on_wake()
    app.auto_playback.tick()
    assert len(sd.calls) == 1


def test_old_queued_window_expires_instead_of_downloading(make_app, project: Path, clock, sd: FakeSd) -> None:
    enable(project, h3c_auto=False)
    at(clock, "06:00:00", day="2026-12-11")
    app = make_app(playback_runner=sd)
    app.state.playback_add_batch("old", "2026-12-11", "live", "2026-12-11T06:30:08+07:00",
                                 [("C6N", "06:00", "06:30")])
    at(clock, "05:00:00")  # 2026-12-15: ngày N-4 là 2026-12-11
    app.auto_playback.tick()
    assert app.state.playback_job("2026-12-11", "C6N", "06:00")["status"] == "expired" and not sd.calls


def test_window_from_three_days_ago_is_not_expired(make_app, project: Path, clock, sd: FakeSd) -> None:
    enable(project, h3c_auto=False)
    at(clock, "06:00:00", day="2026-12-12")
    app = make_app(playback_runner=sd)
    app.state.playback_add_batch("old", "2026-12-12", "live", "2026-12-12T06:30:08+07:00",
                                 [("C6N", "06:00", "06:30")])
    at(clock, "23:00:00")  # 2026-12-15: quá 72 giờ nhưng chưa tới lượt dọn
    app.auto_playback.tick()
    assert app.state.playback_job("2026-12-12", "C6N", "06:00")["status"] != "expired"


def test_media_cleanup_runs_once_a_day(make_app, project: Path, clock, sd: FakeSd) -> None:
    import os
    import time

    def snap(app, day: str) -> Path:
        path = app.config.data_dir / f"snapshots/C6N/{day}_08-00-00.jpg"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"x")
        os.utime(path, (time.time() - 3600,) * 2)
        return path

    enable(project)
    at(clock, "00:30:00")  # 2026-12-15
    app = make_app(playback_runner=sd)
    first, keep = snap(app, "2026-12-11"), snap(app, "2026-12-12")
    app.media_cleanup()
    assert not first.exists() and keep.exists()
    again = snap(app, "2026-12-11")
    at(clock, "23:59:00")
    app.media_cleanup()  # cùng ngày: không dọn lần hai
    assert again.exists() and keep.exists()
    at(clock, "00:10:00", day="2026-12-16")
    app.media_cleanup()  # sang ngày mới: chỉ xoá ngày 12/12
    assert not keep.exists() and again.exists()


def test_status_for_dashboard(make_app, project: Path, clock, sd: FakeSd) -> None:
    from ezviz_monitor.status_info import build_state

    enable(project)
    at(clock, "08:31:00")
    app = make_app(playback_runner=sd)
    for _ in range(10):
        app.auto_playback.tick()
    state = build_state(app.config, clock, app.state, app.snapshots, playback=app.auto_playback)
    c6n = next(c for c in state["cameras"] if c["name"] == "C6N")["auto_playback"]
    assert c6n["enabled"] and c6n["today_done"] == 5 and c6n["today_windows"] == 15
    assert c6n["next_run_at"].startswith("2026-12-15T09:00:08")
    assert c6n["last"]["status"] == "done" and c6n["saved_at"]
    assert state["open_end"] == "13:30" and state["media_retention_days"] == 4
