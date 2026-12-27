"""Bộ mẫu cấu hình chạy ở cả bản Python và bản Swift (100 FR-S02, SC-S02).

Swift đọc cùng file trong macos/Tests/EZVIZBackendTests/SharedCasesTests.swift. Đổi quy tắc cấu hình thì thêm mẫu ở đây.
"""

from __future__ import annotations

import json
from datetime import time
from pathlib import Path
from typing import Any

import pytest

from ezviz_monitor.config import Config, ConfigError, load_config

CASES = json.loads((Path(__file__).parents[1] / "shared" / "config_cases.json").read_text(encoding="utf-8"))


def hhmm(value: time) -> str:
    return f"{value:%H:%M}"


def types(value: Any) -> Any:
    return value if value == "all" else list(value)


def dump(config: Config) -> dict[str, Any]:
    """Mọi trường cấu hình sau khi đọc; phải giống `dump` bên Swift."""
    s, c = config.schedule, config.clips
    return {
        "data_dir": str(config.data_dir.relative_to(config.project_dir)) if config.data_dir.is_relative_to(config.project_dir)
        else str(config.data_dir),
        "retention_days": config.retention_days,
        "media_retention_days": config.media_retention_days,
        "schedule": [hhmm(s.open_start), hhmm(s.open_end), s.daily_job_delay_minutes, s.alarm_poll_seconds,
                     s.status_poll_seconds, s.sd_check_hours, s.snapshot_minutes, s.door_snapshot_seconds],
        "abnormal": [types(config.abnormal.alarm_types), config.abnormal.notify_group_seconds],
        "person": types(config.customer.person_alarm_types),
        "clips": [c.enabled, c.pre_seconds, c.post_seconds, c.merge_gap_seconds, c.max_seconds, c.max_concurrent,
                  c.height, c.fps, c.keep_source],
        "min_free_gb": config.disk.min_free_gb,
        "notify": [config.notify.macos, config.notify.telegram],
        "playback_auto": config.playback.auto,
        "cameras": [[cam.name, cam.serial, cam.channel, cam.door, cam.door_description, cam.enabled, cam.snapshot_seconds,
                     cam.snapshot_interval(s), cam.auto_playback] for cam in config.cameras],
        "auto_playback": [cam.name for cam in config.auto_playback_cameras],
    }


def test_case_names_are_unique() -> None:
    names = [c["name"] for c in CASES]
    assert len(names) == len(set(names)) and len(names) >= 50


@pytest.mark.parametrize("case", CASES, ids=[c["name"] for c in CASES])
def test_config_case(case: dict[str, Any], tmp_path: Path) -> None:
    project = tmp_path.resolve()
    (project / "config.toml").write_text(case["toml"], encoding="utf-8")
    if case["error_field"] is None:
        assert dump(load_config(project)) == case["expect"]
        return
    with pytest.raises(ConfigError) as err:
        load_config(project)
    assert err.value.field == case["error_field"]
    if case["error"] is None:
        assert "sai cú pháp TOML: " in str(err.value)
    else:
        assert str(err.value) == case["error"]
