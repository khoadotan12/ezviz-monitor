"""005 §4: giữ ảnh và video 72 giờ; chỉ trong hai thư mục do app quản lý, chỉ trên file tạm của test."""

from __future__ import annotations

import os
import time
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from ezviz_monitor.monitor.media_retention import cleanup_media, media_time

TZ = ZoneInfo("Asia/Ho_Chi_Minh")
NOW = datetime(2026, 12, 18, 9, 0, tzinfo=TZ)
OLD = time.time() - 3600


def touch(path: Path, old: bool = True) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x" * 10)
    if old:
        os.utime(path, (OLD, OLD))
    return path


def tree(data: Path) -> dict[str, Path]:
    files = {
        # Ảnh: tính theo giờ chụp.
        "snap_old": touch(data / "snapshots/C6N/2026-12-15_08-59-59.jpg"),
        "snap_edge": touch(data / "snapshots/H3C/2026-12-15_09-00-00.jpg"),
        "snap_new": touch(data / "snapshots/H3C/2026-12-17_10-00-00_2.jpg"),
        # Video: tính theo giờ kết thúc đoạn.
        "mp4_old": touch(data / "playback/C6N/2026-12-15/C6N_20261215_08-50-00.mp4".replace("08-50-00", "085000-085500")),
        "mp4_ends_after": touch(data / "playback/C6N/2026-12-15/C6N_20261215_085800-090300.mp4"),
        "partial_old": touch(data / "playback/H3C/2026-12-14/H3C_20261214_120000-120100_partial.mp4"),
        "unknown": touch(data / "playback/H3C/2026-12-14/ghi-chu.mp4"),
        "tmp": touch(data / "snapshots/C6N/2026-12-01_08-00-00.jpg.part"),
        "work": touch(data / "playback/C6N/2026-12-15/.download-abc/source.flv"),
        "recent": touch(data / "snapshots/C6N/2026-12-10_08-00-00.jpg", old=False),
        "events": touch(data / "events.jsonl"),
        "clip": touch(data / "clips/C6N/2026-12-01_08-00-00.mp4"),
    }
    outside = data.parent / "outside"
    files["outside"] = touch(outside / "2026-12-01_08-00-00.jpg")
    (data / "snapshots/LINK").symlink_to(outside, target_is_directory=True)
    files["link_file"] = data / "snapshots/C6N/2026-12-01_07-00-00.jpg"
    files["link_file"].symlink_to(files["outside"])
    return files


def test_media_time_uses_capture_and_recording_end() -> None:
    assert media_time("snapshots", "2026-12-15_08-59-59.jpg") == datetime(2026, 12, 15, 8, 59, 59, tzinfo=TZ)
    assert media_time("playback", "C6N_20261215_085800-090300_partial.mp4") == datetime(2026, 12, 15, 9, 3,
                                                                                         tzinfo=TZ)
    assert media_time("playback", "ghi-chu.mp4") is None


def test_dry_run_lists_without_deleting(tmp_path: Path) -> None:
    data = tmp_path / "data"
    files = tree(data)
    result = cleanup_media(data, NOW, 72, dry_run=True)
    assert set(result.files) == {files["snap_old"], files["mp4_old"], files["partial_old"]}
    assert all(p.exists() for p in files.values())


def test_cleanup_keeps_everything_outside_the_policy(tmp_path: Path) -> None:
    data = tmp_path / "data"
    files = tree(data)
    busy = {data / "playback/H3C/2026-12-14"}
    result = cleanup_media(data, NOW, 72, busy=lambda folder: folder in busy)
    assert set(result.files) == {files["snap_old"], files["mp4_old"]}
    for key in ("snap_edge", "snap_new", "mp4_ends_after", "partial_old", "unknown", "tmp", "work", "recent",
                "events", "clip", "outside"):
        assert files[key].exists(), key
    assert files["link_file"].is_symlink()  # symlink không bị đụng tới, đích ngoài thư mục càng không
    # Lần sau, khi thư mục hết bận: video cũ được xoá, thư mục ngày rỗng được dọn, thư mục camera giữ lại.
    files["unknown"].unlink()
    cleanup_media(data, NOW, 72)
    assert not (data / "playback/H3C/2026-12-14").exists()
    assert (data / "playback/H3C").is_dir() and (data / "snapshots/C6N").is_dir()
    assert files["work"].exists()


def test_no_managed_roots_is_a_no_op(tmp_path: Path) -> None:
    assert cleanup_media(tmp_path / "missing", NOW, 72).files == []


def test_validate_treats_cleaned_snapshots_as_expired(tmp_path: Path) -> None:
    from datetime import timedelta

    from ezviz_monitor.store.events_log import EventsLog, build_record
    from ezviz_monitor.store.validate import validate

    data = tmp_path / "data"
    log = EventsLog(data / "events.jsonl")
    for when, name in ((NOW - timedelta(hours=100), "2026-12-14_05-00-00.jpg"),
                       (NOW - timedelta(hours=1), "2026-12-18_08-00-00.jpg")):
        log.append(build_record(type="scheduled", camera="C6N", device_serial="S", when=when,
                                window="customer_count", abnormal=False, source="live", camera_online=True,
                                image=f"snapshots/C6N/{name}", image_status="ok"))
    report = validate(data, media_cutoff=NOW - timedelta(hours=72))
    assert report.expired == 1
    assert report.errors == ["dòng 2: image_status = ok nhưng không có file snapshots/C6N/2026-12-18_08-00-00.jpg"]
