"""T016: bản ghi do events_log tạo đều hợp lệ theo schema; bản sao schema trong package giống hệt."""

from __future__ import annotations

import json
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import jsonschema
import pytest

from ezviz_monitor.store.events_log import build_record

ROOT = Path(__file__).resolve().parents[2]
CONTRACT = ROOT / "specs/001-ezviz-monitor-export/contracts/events-jsonl.schema.json"
PACKAGED = ROOT / "src/ezviz_monitor/store/events-jsonl.schema.json"
TZ = ZoneInfo("Asia/Ho_Chi_Minh")
WHEN = datetime(2026, 12, 15, 8, 15, 2, tzinfo=TZ)
COMMON = dict(camera="C6N", device_serial="SERIALC6N", when=WHEN, source="live", camera_online=True)

RECORDS = [
    build_record(type="event", window="after_hours", abnormal=True, event_type=10002, event_name="Motion",
                 image="snapshots/C6N/2026-12-15_08-15-02.jpg", image_status="ok", id="ezviz-1", **COMMON),
    build_record(type="event", window="after_hours", abnormal=False, event_type=10002, event_name="Motion",
                 image=None, image_status="missing", id="ezviz-2", **COMMON),
    build_record(type="event", window="customer_count", abnormal=False, event_type=10010, event_name="Human",
                 image=None, image_status="encrypted", id="ezviz-3", **COMMON),
    build_record(type="scheduled", window="customer_count", abnormal=False,
                 image="snapshots/C6N/2026-12-15_08-15-02_2.jpg", image_status="ok", **COMMON),
    build_record(type="status", window="after_hours", abnormal=True, status_kind="offline", detail="x", **COMMON),
    build_record(type="video_clip", window="customer_count", abnormal=False, id="clip-C6N-20261215-081502",
                 clip="clips/C6N/2026-12-15_08-15-02.mp4", clip_start="2026-12-15T08:15:02+07:00",
                 clip_end="2026-12-15T08:15:24+07:00", duration_s=22, alarm_ids=["ezviz-3"], clip_status="ok",
                 **{**COMMON, "source": "daily_job"}),
    build_record(type="coverage", window="customer_count", abnormal=False, id="coverage-2026-12-15-C6N",
                 open_start="06:00", open_end="12:00", events_count=3, person_events_count=2, clips_count=1,
                 clips_total_s=22, scheduled_count=0, gaps=[{"from": "2026-12-15T06:00:00+07:00",
                 "to": "2026-12-15T07:00:00+07:00", "reason": "mac_off_no_snapshots"}], clip_fallback_reason=None,
                 **{**COMMON, "source": "daily_job", "camera_online": None}),
]


@pytest.mark.parametrize("record", RECORDS, ids=lambda r: r["type"])
def test_records_valid(record: dict) -> None:
    schema = json.loads(CONTRACT.read_text(encoding="utf-8"))
    jsonschema.validate(record, schema)


def test_packaged_schema_identical() -> None:
    assert PACKAGED.read_bytes() == CONTRACT.read_bytes()
