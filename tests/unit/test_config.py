"""T010: cấu hình mặc định, ràng buộc từng trường, secret bắt buộc, tên camera mặc định."""

from __future__ import annotations

import tomllib
from datetime import time
from pathlib import Path

import pytest

from ezviz_monitor.config import ConfigError, default_camera_name, load_config, load_secrets, parse_config
from tests.conftest import CONFIG_TOML, write_env


def base() -> dict:
    return tomllib.loads(CONFIG_TOML)


def test_defaults(project: Path) -> None:
    config = load_config(project)
    assert config.data_dir == (project / "data").resolve()
    assert config.retention_days == 30
    assert config.schedule.open_start == time(6) and config.schedule.open_end == time(12)
    assert config.schedule.daily_job_delay_minutes == 15
    assert config.schedule.door_snapshot_seconds == 60
    assert config.abnormal.alarm_types == "all" and config.abnormal.notify_group_seconds == 60
    assert config.customer.person_alarm_types == "all"
    assert config.clips.max_concurrent == 2 and config.clips.pre_seconds == 5 and config.clips.post_seconds == 10
    assert config.disk.min_free_gb == 5
    assert config.door_camera and config.door_camera.name == "C6N"
    assert config.camera("H3C").channel == 1 and config.camera("H3C").enabled


@pytest.mark.parametrize(
    "mutate, field",
    [
        (lambda r: r.update(retention_days=0), "retention_days"),
        (lambda r: r.update(data_dir="."), "data_dir"),
        (lambda r: r["schedule"].update(open_start="12:00", open_end="06:00"), "schedule.open_start"),
        (lambda r: r["schedule"].update(open_end="25:00"), "schedule.open_end"),
        (lambda r: r["schedule"].update(alarm_poll_seconds=10), "schedule.alarm_poll_seconds"),
        (lambda r: r["schedule"].update(status_poll_seconds=30), "schedule.status_poll_seconds"),
        (lambda r: r["schedule"].update(sd_check_hours=0), "schedule.sd_check_hours"),
        (lambda r: r["schedule"].update(snapshot_minutes=0), "schedule.snapshot_minutes"),
        (lambda r: r["schedule"].update(door_snapshot_seconds=10), "schedule.door_snapshot_seconds"),
        (lambda r: r["schedule"].update(daily_job_delay_minutes=-1), "schedule.daily_job_delay_minutes"),
        (lambda r: r["abnormal"].update(alarm_types="some"), "abnormal.alarm_types"),
        (lambda r: r.setdefault("customer", {}).update(person_alarm_types=[1, "x"]), "customer.person_alarm_types"),
        (lambda r: r["clips"].update(max_seconds=5), "clips.max_seconds"),
        (lambda r: r["clips"].update(max_concurrent=3), "clips.max_concurrent"),
        (lambda r: r["clips"].update(enabled="yes"), "clips.enabled"),
        (lambda r: r.setdefault("disk", {}).update(min_free_gb=-1), "disk.min_free_gb"),
        (lambda r: r["cameras"][1].update(name="Quầy thu ngân"), "cameras[2].name"),
        (lambda r: r["cameras"][1].update(name="C6N"), "cameras[2].name"),
        (lambda r: r["cameras"][1].update(serial="SERIALC6N"), "cameras[2].serial"),
        (lambda r: r["cameras"][1].update(serial=""), "cameras[2].serial"),
        (lambda r: r["cameras"][0].update(channel=0), "cameras[1].channel"),
        (lambda r: r["cameras"][0].update(door=False), "cameras.door"),
        (lambda r: r["cameras"][1].update(door=True), "cameras.door"),
        (lambda r: r.update(cameras=[]), "cameras"),
    ],
)
def test_invalid_fields_name_the_field(project: Path, mutate, field: str) -> None:
    raw = base()
    mutate(raw)
    with pytest.raises(ConfigError) as err:
        parse_config(raw, project)
    assert err.value.field == field
    assert field in str(err.value)


def test_door_camera_disabled_counts_as_missing(project: Path) -> None:
    raw = base()
    raw["cameras"][0]["enabled"] = False
    with pytest.raises(ConfigError, match="cameras.door"):
        parse_config(raw, project)


@pytest.mark.parametrize("missing", ["EZVIZ_APP_KEY", "EZVIZ_APP_SECRET"])
def test_missing_ezviz_secret(project: Path, missing: str) -> None:
    write_env(project, **{missing: ""})
    with pytest.raises(ConfigError) as err:
        load_secrets(project)
    assert err.value.field == missing


def test_secrets_loaded_and_validate_codes(project: Path) -> None:
    write_env(project, EZVIZ_VALIDATE_CODE_C6N="ABCDEF")
    secrets = load_secrets(project)
    assert secrets.telegram_configured
    assert secrets.validate_code("c6n") == "ABCDEF"
    assert secrets.ezviz_api_base == "https://open.ezvizlife.com"


@pytest.mark.parametrize(
    "app_name, model, serial, taken, expected",
    [
        ("Cửa trước", "CS-C6N", "BA1234567", set(), "Cua_truoc"),
        ("Quầy thu ngân", "", "BA1234567", set(), "Quay_thu_ngan"),
        ("Đường đi", "", "X", set(), "Duong_di"),
        ("!!!", "CS-C6N", "BA1234567", set(), "CS-C6N"),
        ("", "", "BA1234567", set(), "4567"),
        ("Kho", "", "S", {"Kho"}, "Kho_2"),
        ("Kho", "", "S", {"Kho", "Kho_2"}, "Kho_3"),
        ("a" * 40, "", "S", set(), "a" * 32),
    ],
)
def test_default_camera_name(app_name, model, serial, taken, expected) -> None:
    assert default_camera_name(app_name, model, serial, taken) == expected
