"""T014: chế độ theo giờ (R12)."""

from __future__ import annotations

from datetime import date, datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import pytest

from ezviz_monitor.config import load_config
from ezviz_monitor.monitor.modes import Modes

TZ = ZoneInfo("Asia/Ho_Chi_Minh")


@pytest.fixture
def modes(project: Path) -> Modes:
    return Modes(load_config(project))


@pytest.mark.parametrize(
    "hhmmss, window",
    [("05:59:59", "after_hours"), ("06:00:00", "customer_count"), ("11:59:59", "customer_count"),
     ("12:00:00", "after_hours"), ("22:30:00", "after_hours")],
)
def test_window_boundaries(modes: Modes, hhmmss: str, window: str) -> None:
    when = datetime.fromisoformat(f"2026-12-15T{hhmmss}").replace(tzinfo=TZ)
    assert modes.window_for(when) == window


def test_window_uses_event_time_not_processing_time(modes: Modes) -> None:
    # Sự kiện 08:15 được xử lý lúc 14:00 (bắt kịp) vẫn thuộc giờ mở cửa.
    event_time = datetime(2026, 12, 15, 8, 15, tzinfo=TZ)
    assert modes.window_for(event_time) == "customer_count"
    assert not modes.is_abnormal(10002, event_time)
    assert modes.is_abnormal(10002, datetime(2026, 12, 15, 22, 30, tzinfo=TZ))


def test_daily_job_due(modes: Modes) -> None:
    day = date(2026, 12, 15)
    assert not modes.daily_job_due(day, datetime(2026, 12, 15, 12, 14, tzinfo=TZ))
    assert modes.daily_job_due(day, datetime(2026, 12, 15, 12, 15, tzinfo=TZ))
