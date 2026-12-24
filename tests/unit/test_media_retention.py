"""005 §4: mỗi ngày xoá đúng ngày N-4; chỉ trong hai thư mục do app quản lý, chỉ trên file tạm của test."""

from __future__ import annotations

import os
import time
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

from ezviz_monitor.monitor.media_retention import cleanup_media, media_day, target_day

TZ = ZoneInfo("Asia/Ho_Chi_Minh")
TODAY = date(2026, 12, 22)
DAY = date(2026, 12, 18)  # N-4
OLD = time.time() - 3600


def touch(path: Path, old: bool = True) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x" * 10)
    if old:
        os.utime(path, (OLD, OLD))
    return path


def tree(data: Path) -> dict[str, Path]:
    files = {
        "snap_first": touch(data / "snapshots/C6N/2026-12-18_00-00-00.jpg"),
        "snap_last": touch(data / "snapshots/H3C/2026-12-18_23-59-59_2.jpg"),
        "snap_next_day": touch(data / "snapshots/H3C/2026-12-19_00-00-00.jpg"),
        "snap_older": touch(data / "snapshots/H3C/2026-12-17_10-00-00.jpg"),
        "mp4": touch(data / "playback/C6N/2026-12-18/C6N_20261218_085000-085500.mp4"),
        "mp4_partial": touch(data / "playback/H3C/2026-12-18/H3C_20261218_120000-120100_partial.mp4"),
        "mp4_next_day": touch(data / "playback/C6N/2026-12-19/C6N_20261219_060000-060500.mp4"),
        "mp4_older": touch(data / "playback/C6N/2026-12-17/C6N_20261217_060000-060500.mp4"),
        "unknown": touch(data / "playback/H3C/2026-12-18/ghi-chu.mp4"),
        "tmp": touch(data / "snapshots/C6N/2026-12-18_08-00-00.jpg.part"),
        "work": touch(data / "playback/C6N/2026-12-18/.download-abc/source.flv"),
        "recent": touch(data / "snapshots/C6N/2026-12-18_09-00-00.jpg", old=False),
        "events": touch(data / "events.jsonl"),
        "clip": touch(data / "clips/C6N/2026-12-18_08-00-00.mp4"),
    }
    outside = data.parent / "outside"
    files["outside"] = touch(outside / "2026-12-18_08-00-00.jpg")
    (data / "snapshots/LINK").symlink_to(outside, target_is_directory=True)
    files["link_file"] = data / "snapshots/C6N/2026-12-18_07-00-00.jpg"
    files["link_file"].symlink_to(files["outside"])
    return files


TARGET = {"snap_first", "snap_last", "mp4", "mp4_partial"}


def test_media_day_comes_from_the_file_name() -> None:
    assert media_day("snapshots", "2026-12-15_08-59-59.jpg") == date(2026, 12, 15)
    assert media_day("playback", "C6N_20261215_085800-090300_partial.mp4") == date(2026, 12, 15)
    assert media_day("playback", "ghi-chu.mp4") is None
    assert media_day("snapshots", "2026-13-40_08-59-59.jpg") is None


def test_dry_run_lists_only_day_n_minus_4(tmp_path: Path) -> None:
    data = tmp_path / "data"
    files = tree(data)
    result = cleanup_media(data, [DAY], dry_run=True)
    assert target_day(TODAY, 4) == DAY and result.days_found == [DAY]
    assert set(result.files) == {files[k] for k in TARGET}
    assert all(p.exists() for p in files.values())


def test_cleanup_keeps_every_other_day_and_unmanaged_file(tmp_path: Path) -> None:
    data = tmp_path / "data"
    files = tree(data)
    busy = {data / "playback/H3C/2026-12-18"}
    cleanup_media(data, [DAY], busy=lambda folder: folder in busy)
    gone = TARGET - {"mp4_partial"}
    for key, path in files.items():
        assert path.exists() == (key not in gone), key
    assert files["link_file"].is_symlink()  # symlink không bị đụng tới, đích ngoài thư mục càng không
    # Khi thư mục hết bận: video được xoá, thư mục ngày rỗng được dọn, thư mục camera giữ lại.
    files["unknown"].unlink()
    cleanup_media(data, [DAY])
    assert not (data / "playback/H3C/2026-12-18").exists()
    assert (data / "playback/H3C").is_dir() and (data / "snapshots/C6N").is_dir()
    assert files["work"].exists() and files["mp4_older"].exists()


def test_no_managed_roots_is_a_no_op(tmp_path: Path) -> None:
    assert cleanup_media(tmp_path / "missing", [DAY]).files == []


def test_validate_treats_cleaned_snapshots_as_expired(tmp_path: Path) -> None:
    from ezviz_monitor.store.events_log import EventsLog, build_record
    from ezviz_monitor.store.validate import validate

    data = tmp_path / "data"
    log = EventsLog(data / "events.jsonl")
    for day in (18, 19):
        log.append(build_record(type="scheduled", camera="C6N", device_serial="S",
                                when=datetime(2026, 12, day, 8, 0, tzinfo=TZ), window="customer_count",
                                abnormal=False, source="live", camera_online=True,
                                image=f"snapshots/C6N/2026-12-{day}_08-00-00.jpg", image_status="ok"))
    report = validate(data, cleaned_through=TODAY - timedelta(days=4))
    assert report.expired == 1
    assert report.errors == ["dòng 2: image_status = ok nhưng không có file snapshots/C6N/2026-12-19_08-00-00.jpg"]


def test_media_counts_match_what_tomorrow_deletes(tmp_path: Path) -> None:
    from ezviz_monitor.status_info import media_counts

    data = tmp_path / "data"
    touch(data / "snapshots/C6N/2026-12-22_08-00-00.jpg")
    touch(data / "snapshots/C6N/2026-12-21_08-00-00.jpg")
    touch(data / "snapshots/H3C/2026-12-19_08-00-00.jpg")
    touch(data / "snapshots/H3C/2026-12-19_08-05-00.jpg.part")
    touch(data / "playback/C6N/2026-12-22/C6N_20261222_060000-060500.mp4")
    touch(data / "playback/C6N/2026-12-19/C6N_20261219_060000-060500.mp4")
    touch(data / "playback/C6N/2026-12-19/C6N_20261219_060500-060600_partial.mp4")
    touch(data / "playback/C6N/2026-12-19/.download-x/C6N_20261219_070000-070500.mp4")
    touch(data / "snapshots/C6N/2026-12-10_08-00-00.jpg")
    counts = media_counts(data, TODAY, 4)
    assert counts == {
        "delete_date": "2026-12-19", "delete_days": ["2026-12-10", "2026-12-19"],
        "snapshots_today": 1, "snapshots_total": 4, "snapshots_delete_tomorrow": 2,
        "playback_today": 1, "playback_total": 3, "playback_delete_tomorrow": 2,
    }
    gone = cleanup_media(data, [date(2026, 12, 10), date(2026, 12, 19)], dry_run=True).files
    assert len(gone) == counts["snapshots_delete_tomorrow"] + counts["playback_delete_tomorrow"]
    assert media_counts(tmp_path / "missing", TODAY, 4)["snapshots_total"] == 0
