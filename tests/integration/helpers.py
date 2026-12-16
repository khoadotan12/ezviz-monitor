"""Tiện ích chạy tiến trình giả theo đồng hồ giả."""

from __future__ import annotations

from pathlib import Path
from typing import Any

from tests.conftest import read_events


def start(app: Any) -> None:
    """Giống lệnh `run`: bắt kịp trước, rồi tick đầu tiên."""
    app.alarms.catchup()
    app.scheduler.tick()


def run_for(app: Any, clock: Any, seconds: int, step: int = 5) -> None:
    for _ in range(seconds // step):
        clock.advance(step)
        app.scheduler.tick()


def events(project: Path, type_: str = "event") -> list[dict]:
    latest: dict[str, dict] = {}
    for record in read_events(project):
        latest[record["id"]] = record
    return [r for r in latest.values() if r["type"] == type_]
