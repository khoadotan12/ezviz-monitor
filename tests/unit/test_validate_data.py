"""T067: validate-data (SC-004)."""

from __future__ import annotations

import json
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from ezviz_monitor.store.events_log import build_record
from ezviz_monitor.store.validate import validate

TZ = ZoneInfo("Asia/Ho_Chi_Minh")
WHEN = datetime(2026, 12, 15, 22, 0, tzinfo=TZ)


def event(rid: str, image: str | None, status: str = "ok") -> dict:
    return build_record(id=rid, type="event", camera="C6N", device_serial="S", when=WHEN, window="after_hours",
                        abnormal=True, source="live", camera_online=True, event_type=10002, event_name="Motion",
                        image=image, image_status=status)


def write(data: Path, lines: list) -> None:
    data.mkdir(parents=True, exist_ok=True)
    (data / "events.jsonl").write_text(
        "".join((x if isinstance(x, str) else json.dumps(x, ensure_ascii=False)) + "\n" for x in lines),
        encoding="utf-8")


def touch(data: Path, rel: str) -> None:
    (data / rel).parent.mkdir(parents=True, exist_ok=True)
    (data / rel).write_bytes(b"x")


def test_valid_folder(tmp_path: Path) -> None:
    rel = "snapshots/C6N/2026-12-15_22-00-00.jpg"
    touch(tmp_path, rel)
    # dòng đầu failed, dòng sau cùng id đã ok: xét theo dòng cuối
    write(tmp_path, [event("ezviz-1", None, "failed"), event("ezviz-1", rel)])
    (tmp_path / ".heartbeat").write_text("x")
    touch(tmp_path, "snapshots/C6N/2026-12-15_22-00-01.jpg.part")
    report = validate(tmp_path)
    assert report.ok, report.errors
    assert (report.lines, report.records, report.files) == (2, 1, 1)


def test_detects_every_problem(tmp_path: Path) -> None:
    good = "snapshots/C6N/2026-12-15_22-00-00.jpg"
    orphan = "snapshots/C6N/2026-12-15_23-00-00.jpg"
    touch(tmp_path, good)
    touch(tmp_path, orphan)
    bad_enum = event("ezviz-2", None, "missing")
    bad_enum["window"] = "night"
    missing_field = event("ezviz-3", None, "missing")
    del missing_field["event_type"]
    write(tmp_path, [
        "{not json",
        bad_enum,
        missing_field,
        event("ezviz-4", "snapshots/C6N/2026-12-15_21-00-00.jpg"),  # ok nhưng không có file
        event("ezviz-5", good),
        event("ezviz-6", good),  # 2 id cùng trỏ tới 1 file
    ])
    errors = "\n".join(validate(tmp_path).errors)
    assert "dòng 1: không phải JSON" in errors
    assert "dòng 2: window = 'night'" in errors
    assert "dòng 3: thiếu trường event_type" in errors
    assert "dòng 4: image_status = ok nhưng không có file" in errors
    assert "có 2 id khác nhau trỏ tới" in errors
    assert f"file {orphan} không có dòng nào" in errors
