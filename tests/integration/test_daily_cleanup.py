"""007: dữ liệu cũ chỉ bị xoá sau khi người dùng đồng ý; huỷ thì giữ nguyên và hôm sau hỏi lại."""

from __future__ import annotations

import os
import time
from datetime import datetime
from pathlib import Path

import pytest

from ezviz_monitor.monitor.daily_cleanup import StalePrompt
from ezviz_monitor.store.events_log import build_record
from tests.integration.test_auto_playback import at
from tests.integration.test_serve import run_server, wait_for


def touch(path: Path) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x" * 10)
    os.utime(path, (time.time() - 3600,) * 2)
    return path


def snap(data: Path, day: str, hour: str = "08") -> Path:
    return touch(data / f"snapshots/C6N/{day}_{hour}-00-00.jpg")


def video(data: Path, day: str) -> Path:
    return touch(data / f"playback/C6N/{day}/C6N_{day.replace('-', '')}_060000-060500.mp4")


def test_nothing_is_deleted_until_confirmed(make_app, clock) -> None:
    at(clock, "00:30:00", day="2026-12-15")
    app = make_app()
    data = app.config.data_dir
    old, clip, keep = snap(data, "2026-12-11"), video(data, "2026-12-11"), snap(data, "2026-12-12")
    app.cleaner.check()
    p = app.cleaner.prompt
    assert p is not None and p.payload()["days"] == ["2026-12-11"]
    assert (p.snapshots, p.playback, p.bytes) == (1, 1, 20)
    app.scheduler.tick()  # job theo lịch cũng chỉ hỏi
    assert old.exists() and clip.exists()
    late = snap(data, "2026-12-11", "09")  # xuất hiện sau khi hỏi: không xoá khi chưa được liệt kê
    assert app.cleaner.answer(p.id, True) == {"deleted": 2}
    assert not old.exists() and not clip.exists() and keep.exists() and late.exists()
    app.cleaner.check()
    assert app.cleaner.prompt is None  # mỗi ngày hỏi một lần
    at(clock, "00:30:00", day="2026-12-16")
    app.cleaner.check()
    assert app.cleaner.prompt.payload()["days"] == ["2026-12-11", "2026-12-12"]  # còn file nên hôm sau hỏi lại


def test_every_older_day_is_asked_and_deleted_together(make_app, clock) -> None:
    """008: ngày app không chạy và ngày cũ vừa tải lại cũng được hỏi cùng ngày N-4."""
    at(clock, "00:30:00", day="2026-12-24")
    app = make_app()
    data = app.config.data_dir
    old = [snap(data, "2026-12-01"), video(data, "2026-12-19"), video(data, "2026-12-20")]
    keep = [video(data, "2026-12-21"), snap(data, "2026-12-23")]
    app.cleaner.check()
    p = app.cleaner.prompt
    assert p.payload()["days"] == ["2026-12-01", "2026-12-19", "2026-12-20"]
    assert app.cleaner.answer(p.id, True) == {"deleted": 3}
    assert not any(f.exists() for f in old) and all(f.exists() for f in keep)
    again = video(data, "2026-12-19")  # tải lại sau khi đã xoá
    at(clock, "00:30:00", day="2026-12-25")
    app.cleaner.check()
    assert app.cleaner.prompt.payload()["days"] == ["2026-12-19", "2026-12-21"] and again.exists()


def test_cancel_keeps_everything_and_asks_again_next_day(make_app, clock) -> None:
    at(clock, "00:30:00", day="2026-12-15")
    app = make_app()
    data = app.config.data_dir
    first, second = snap(data, "2026-12-11"), snap(data, "2026-12-12")
    app.cleaner.check()
    app.cleaner.answer(app.cleaner.prompt.id, False)
    app = make_app()  # khởi động lại trong ngày: không hỏi lại
    at(clock, "23:50:00", day="2026-12-15")
    app.cleaner.check()
    assert app.cleaner.prompt is None and first.exists() and second.exists()
    at(clock, "00:10:00", day="2026-12-16")
    app.cleaner.check()
    p = app.cleaner.prompt
    assert p.payload()["days"] == ["2026-12-11", "2026-12-12"]  # ngày bị hoãn và ngày N-4 mới
    app.cleaner.answer(p.id, True)
    assert not first.exists() and not second.exists()


def test_unanswered_prompt_rolls_over(make_app, clock) -> None:
    at(clock, "00:30:00", day="2026-12-15")
    app = make_app()
    data = app.config.data_dir
    snap(data, "2026-12-11"), snap(data, "2026-12-12")
    app.cleaner.check()
    stale = app.cleaner.prompt.id
    app.cleaner.check()
    assert app.cleaner.prompt.id == stale
    at(clock, "00:10:00", day="2026-12-16")
    app.cleaner.check()
    assert app.cleaner.prompt.payload()["days"] == ["2026-12-11", "2026-12-12"]
    with pytest.raises(StalePrompt):
        app.cleaner.answer(stale, True)
    assert app.cleaner.prompt is not None and len(list((data / "snapshots/C6N").iterdir())) == 2


def test_old_events_and_clips_wait_for_the_same_answer(make_app, clock) -> None:
    at(clock, "00:30:00", day="2026-12-15")
    app = make_app()
    data = app.config.data_dir
    clip = touch(data / "clips/C6N/2026-10-01_08-00-00.mp4")
    app.events.append(build_record(type="status", status_kind="online", camera="C6N", device_serial="S", window="after_hours",
                                   when=datetime(2026, 10, 1, 8, 0, tzinfo=clock.tz), abnormal=False, source="live",
                                   camera_online=True))
    before = app.events.path.read_text(encoding="utf-8")
    app.scheduler.tick()
    payload = app.cleaner.prompt.payload()
    assert (payload["days"], payload["old_lines"], payload["old_files"]) == ([], 1, 1)
    assert clip.exists() and before in app.events.path.read_text(encoding="utf-8")
    app.cleaner.answer(payload["id"], True)
    assert not clip.exists() and "2026-10-01" not in app.events.path.read_text(encoding="utf-8")


def test_no_old_data_means_no_question(make_app, clock) -> None:
    at(clock, "00:30:00", day="2026-12-15")
    app = make_app()
    app.cleaner.check()
    assert app.cleaner.prompt is None and app.state.last_media_cleanup == "2026-12-15"


@pytest.mark.parametrize("confirm", [True, False])
def test_serve_asks_and_obeys(project: Path, cloud, clock, mac, tmp_path: Path, confirm: bool) -> None:
    at(clock, "00:30:00", day="2026-12-15")
    old = snap(project / "data", "2026-12-11")
    _server, stdin, out, thread, result = run_server(project, cloud, clock, mac, tmp_path)
    try:
        prompt = wait_for(out, lambda m: m["type"] == "state" and m["cleanup_prompt"])["cleanup_prompt"]
        assert prompt["days"] == ["2026-12-11"] and old.exists()
        stdin.put({"id": "x", "cmd": "cleanup", "prompt": "khác", "confirm": True})
        assert not wait_for(out, lambda m: m.get("id") == "x")["ok"] and old.exists()
        stdin.put({"id": "y", "cmd": "cleanup", "prompt": prompt["id"], "confirm": confirm})
        assert wait_for(out, lambda m: m.get("id") == "y")["ok"]
        assert old.exists() is not confirm
    finally:
        stdin.close_input()
        thread.join(10)
    assert result["rc"] == 0
