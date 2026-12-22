"""Checkpoint Phase 2: `run` ghi heartbeat ngay; chạy lần thứ hai thì thoát mã 4."""

from __future__ import annotations

from pathlib import Path

import pytest

from ezviz_monitor import cli
from ezviz_monitor.clock import SystemClock
from ezviz_monitor.config import state_dir
from ezviz_monitor.lock import ProcessLock
from ezviz_monitor.monitor.scheduler import Scheduler
from tests.conftest import FakeCloud


def test_second_run_exits_4(project: Path) -> None:
    with ProcessLock(state_dir() / "run.lock"):
        assert cli.main(["run"]) == 4


def test_run_writes_heartbeat_and_registers_jobs(project: Path, cloud: FakeCloud, monkeypatch: pytest.MonkeyPatch) -> None:
    seen: dict = {}
    cloud.clock = SystemClock()  # `run` dùng giờ thật: token giả phải có hạn theo giờ thật

    def fake_forever(self: Scheduler, tick_seconds: float = 5.0) -> None:
        seen["jobs"] = [j.name for j in self.jobs]
        seen["heartbeat"] = (project / "data/.heartbeat").exists()

    monkeypatch.setattr(Scheduler, "run_forever", fake_forever)
    assert cli.main(["run"]) == 0
    assert seen["heartbeat"]
    assert {"flush_outbox", "poll_alarms", "check_online", "flush_groups", "retry_images"} <= set(seen["jobs"])
    assert cloud.token_calls == 1  # bắt kịp lúc khởi động đã gọi API


def test_missing_config_exits_2(project: Path) -> None:
    (project / "config.toml").unlink()
    assert cli.main(["status"]) == 2
