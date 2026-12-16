"""T066: dọn dữ liệu quá hạn (FR-020)."""

from __future__ import annotations

from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from ezviz_monitor.monitor.retention import cleanup
from ezviz_monitor.store.events_log import EventsLog, build_record
from ezviz_monitor.store.validate import validate

TZ = ZoneInfo("Asia/Ho_Chi_Minh")


def add(log: EventsLog, data: Path, day: str, rid: str) -> None:
    when = datetime.fromisoformat(f"{day}T22:00:00").replace(tzinfo=TZ)
    rel = f"snapshots/C6N/{day}_22-00-00.jpg"
    (data / rel).parent.mkdir(parents=True, exist_ok=True)
    (data / rel).write_bytes(b"jpg")
    log.append(build_record(id=rid, type="event", camera="C6N", device_serial="S", when=when,
                            window="after_hours", abnormal=True, source="live", camera_online=True,
                            event_type=10002, event_name="Motion", image=rel, image_status="ok"))


def test_old_lines_and_files_removed_together(tmp_path: Path) -> None:
    log = EventsLog(tmp_path / "events.jsonl")
    add(log, tmp_path, "2026-11-01", "ezviz-old1")
    add(log, tmp_path, "2026-12-10", "ezviz-new1")
    add(log, tmp_path, "2026-11-02", "ezviz-old2")
    add(log, tmp_path, "2026-12-15", "ezviz-new2")
    now = datetime(2026, 12, 15, 23, tzinfo=TZ)

    dry = cleanup(log, tmp_path, now, 30, dry_run=True)
    assert dry.lines_removed == 2 and len(dry.files) == 2
    assert len((tmp_path / "events.jsonl").read_text().splitlines()) == 4  # thử thì không đổi gì

    result = cleanup(log, tmp_path, now, 30)
    assert result.cutoff == "2026-11-16"
    assert result.lines_removed == 2
    ids = [line.split('"id":"')[1].split('"')[0] for line in (tmp_path / "events.jsonl").read_text().splitlines()]
    assert ids == ["ezviz-new1", "ezviz-new2"]  # giữ nguyên thứ tự
    assert sorted(p.name for p in (tmp_path / "snapshots/C6N").iterdir()) == [
        "2026-12-10_22-00-00.jpg", "2026-12-15_22-00-00.jpg"]
    assert not log.has_id("ezviz-old1") and log.has_id("ezviz-new2")
    assert not list(tmp_path.glob("*.tmp"))
    assert validate(tmp_path).ok  # không dòng nào trỏ tới file đã xoá
