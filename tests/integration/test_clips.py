"""T075: ghi clip từ luồng HLS giả do ffmpeg tạo (US7 kịch bản 3, FR-029, FR-031, FR-040)."""

from __future__ import annotations

import shutil
import subprocess
from datetime import timedelta
from pathlib import Path

import pytest

from ezviz_monitor.clock import parse_iso
from tests.conftest import read_events
from tests.integration.clip_helpers import add_person, enable_clips

pytestmark = pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="cần ffmpeg")


@pytest.fixture(scope="module")
def fake_hls(tmp_path_factory: pytest.TempPathFactory) -> Path:
    """Video thử 1280x720, 70 giây, chia đoạn HLS 4 giây như phát lại thẻ nhớ."""
    folder = tmp_path_factory.mktemp("hls")
    subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=1280x720:rate=10",
         "-f", "lavfi", "-i", "sine=frequency=440", "-t", "70", "-c:v", "libx264", "-preset", "ultrafast",
         "-g", "10", "-c:a", "aac", "-f", "hls", "-hls_time", "4", "-hls_list_size", "0",
         str(folder / "playback.m3u8")],
        check=True, timeout=120,
    )
    return folder / "playback.m3u8"


def probe(path: Path) -> dict[str, str]:
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "stream=codec_type,height,r_frame_rate:format=duration",
         "-of", "default=nw=1", str(path)], capture_output=True, text=True, check=True,
    ).stdout
    return dict(line.split("=", 1) for line in out.splitlines())


@pytest.fixture
def clip_app(make_app, project: Path, clock, fake_hls: Path):
    enable_clips(project, max_concurrent=2)
    clock.set("2026-12-15T12:20:00")
    app = make_app(register=False)
    app.daily.threaded = False
    calls: list[tuple] = []

    def live_address(serial, channel, protocol, source_type, start=None, stop=None, code=None):  # noqa: ANN001
        calls.append((protocol, source_type, start, stop))
        return str(fake_hls)

    app.client.live_address = live_address
    app.live_calls = calls
    return app


def test_forty_detections_make_clips_coverage_and_summary(clip_app, project: Path, cloud) -> None:
    app = clip_app
    base = parse_iso("2026-12-15T08:00:00+07:00")
    # 40 lần phát hiện: 8 nhóm, mỗi nhóm 5 lần cách nhau 4 giây, các nhóm cách nhau 10 phút.
    n = 0
    for g in range(8):
        for k in range(5):
            add_person(app, base + timedelta(minutes=10 * g, seconds=4 * k), f"AL{n:03d}")
            n += 1
    app.daily.tick()

    latest = {r["id"]: r for r in read_events(project)}
    clips = [r for r in latest.values() if r["type"] == "video_clip"]
    assert len(clips) == 8
    assert all(r["clip_status"] == "ok" and r["source"] == "daily_job" for r in clips)
    assert sorted(a for r in clips for a in r["alarm_ids"]) == sorted(f"AL{i:03d}" for i in range(40))
    for r in clips:
        assert r["id"] == f"clip-C6N-{parse_iso(r['clip_start']):%Y%m%d-%H%M%S}"
        assert r["clip"] == f"clips/C6N/{parse_iso(r['clip_start']):%Y-%m-%d_%H-%M-%S}.mp4"
        f = project / "data" / r["clip"]
        info = probe(f)
        assert info["height"] == "720" and info["r_frame_rate"] == "10/1"
        assert "audio" not in info.values()  # không tiếng
        assert 0 < float(info["duration"]) <= 60
    # Không còn file nguồn hay file tạm trong thư mục clip.
    assert sorted(p.suffix for p in (project / "data" / "clips" / "C6N").iterdir()) == [".mp4"] * 8

    [coverage] = [r for r in latest.values() if r["type"] == "coverage"]
    assert coverage["id"] == "coverage-2026-12-15-C6N"
    assert coverage["clips_count"] == 8 and coverage["person_events_count"] == 40
    assert coverage["clip_fallback_reason"] is None

    job = app.state.get_day_job("2026-12-15", "C6N")
    assert job["clips_status"] == "done" and job["clips_done"] == 8 and job["summary_sent_at"]
    [summary] = [t for t in cloud.telegram_texts() if "Tổng kết" in t]
    assert "40 lượt phát hiện người → 8 clip" in summary
    assert all(c[1] == 2 for c in app.live_calls)  # phát lại thẻ nhớ


def test_failed_playback_falls_back_and_is_retried(clip_app, project: Path, cloud, clock) -> None:
    app = clip_app
    working = app.client.live_address
    add_person(app, "2026-12-15T08:00:00+07:00", "AL1")

    def broken(*args, **kwargs):  # noqa: ANN002, ANN003
        from ezviz_monitor.ezviz.errors import EzvizError
        raise EzvizError("60019", "không có bản ghi", "")

    app.client.live_address = broken
    app.daily.tick()
    latest = {r["id"]: r for r in read_events(project)}
    [clip] = [r for r in latest.values() if r["type"] == "video_clip"]
    assert clip["clip_status"] == "failed" and clip["clip"] is None
    coverage = latest["coverage-2026-12-15-C6N"]
    assert coverage["clip_fallback_reason"] == "playback_unavailable"
    assert {g["reason"] for g in coverage["gaps"]} >= {"playback_unavailable"}
    assert "dùng ảnh sự kiện thay thế" in [t for t in cloud.telegram_texts() if "Tổng kết" in t][0]
    job = app.state.get_day_job("2026-12-15", "C6N")
    assert job["clips_status"] == "partial" and job["attempts"] == 1

    # Chưa tới 30 phút: chưa thử lại.
    clock.advance(minutes=20)
    app.daily.tick()
    assert app.state.get_day_job("2026-12-15", "C6N")["attempts"] == 1
    # Tới lượt thử lại và lần này lấy được video: clip ok, coverage mới cùng id, không gửi lại tổng kết.
    app.client.live_address = working
    clock.advance(minutes=11)
    app.daily.tick()
    job = app.state.get_day_job("2026-12-15", "C6N")
    assert job["clips_status"] == "done" and job["attempts"] == 2
    latest = {r["id"]: r for r in read_events(project)}
    assert latest[clip["id"]]["clip_status"] == "ok"
    assert latest["coverage-2026-12-15-C6N"]["clip_fallback_reason"] is None
    assert latest["coverage-2026-12-15-C6N"]["clips_count"] == 1
    assert len([t for t in cloud.telegram_texts() if "Tổng kết" in t]) == 1
