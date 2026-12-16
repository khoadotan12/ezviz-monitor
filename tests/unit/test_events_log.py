"""T013: events.jsonl (R10)."""

from __future__ import annotations

import json
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import pytest

from ezviz_monitor.store.events_log import EventsLog, RecordError, build_record

TZ = ZoneInfo("Asia/Ho_Chi_Minh")


def rec(rid: str, status: str = "ok", image: str | None = "snapshots/C6N/2026-12-15_22-00-00.jpg") -> dict:
    return build_record(
        id=rid, type="event", camera="C6N", device_serial="S", when=datetime(2026, 12, 15, 22, tzinfo=TZ),
        window="after_hours", abnormal=True, source="live", camera_online=True, event_type=10002,
        event_name="Motion", image=image, image_status=status,
    )


def test_one_line_per_record_and_latest_wins(tmp_path: Path) -> None:
    log = EventsLog(tmp_path / "events.jsonl")
    log.append(rec("ezviz-1", "failed", None))
    log.append(rec("ezviz-2"))
    log.append(rec("ezviz-1"))
    lines = (tmp_path / "events.jsonl").read_text().splitlines()
    assert len(lines) == 3 and all(json.loads(line) for line in lines)
    reopened = EventsLog(tmp_path / "events.jsonl")
    assert reopened.has_id("ezviz-1") and reopened.has_id("ezviz-2")
    assert reopened.latest("ezviz-1")["image_status"] == "ok"
    assert len(reopened.read_latest()) == 2


def test_partial_last_line_is_cut_on_open(tmp_path: Path) -> None:
    path = tmp_path / "events.jsonl"
    log = EventsLog(path)
    log.append(rec("ezviz-1"))
    with open(path, "a", encoding="utf-8") as fh:
        fh.write('{"id": "ezviz-2", "type": "ev')
    reopened = EventsLog(path)
    assert path.read_text().endswith("\n")
    assert len(path.read_text().splitlines()) == 1
    assert not reopened.has_id("ezviz-2")


def test_timestamp_has_offset_and_date(tmp_path: Path) -> None:
    r = rec("ezviz-9")
    assert r["timestamp"] == "2026-12-15T22:00:00+07:00" and r["date"] == "2026-12-15"


@pytest.mark.parametrize(
    "kwargs",
    [
        {"type": "event"},  # thiếu event_type…
        {"type": "status", "status_kind": "weird"},
        {"type": "scheduled", "image": None, "image_status": "ok"},
        {"type": "video_clip", "clip": "x", "clip_start": "a", "clip_end": "b", "duration_s": 1, "alarm_ids": [],
         "clip_status": "ok"},  # video_clip ngoài giờ
    ],
)
def test_invalid_records_rejected(kwargs: dict) -> None:
    with pytest.raises(RecordError):
        build_record(camera="C6N", device_serial="S", when=datetime(2026, 12, 15, 22, tzinfo=TZ),
                     window="after_hours", abnormal=False, source="live", camera_online=None, **kwargs)
