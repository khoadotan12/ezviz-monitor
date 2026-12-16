"""T106 (002): settings get/set giữ chú thích, kiểm tra bằng parse_config, secret chỉ vào .env."""

from __future__ import annotations

import json
import tomllib
from pathlib import Path

import pytest

from ezviz_monitor import cli
from ezviz_monitor.settings_io import (
    SettingsError,
    set_toml_key,
    settings_get,
    settings_set,
)
from tests.conftest import FAKE_SECRETS


def test_set_toml_key_keeps_comments() -> None:
    text = 'data_dir = "data"  # thư mục\n\n[schedule]\nopen_start = "06:00"   # mở cửa\nopen_end = "12:00"\n'
    out = set_toml_key(text, "schedule", "open_start", "07:30")
    assert 'open_start = "07:30"   # mở cửa' in out
    out = set_toml_key(out, None, "retention_days", 14)
    assert out.startswith('data_dir = "data"  # thư mục\nretention_days = 14\n')
    out = set_toml_key(out, "notify", "macos", False)
    assert tomllib.loads(out)["notify"]["macos"] is False
    assert tomllib.loads(out)["schedule"] == {"open_start": "07:30", "open_end": "12:00"}


def test_get_hides_secrets(project: Path) -> None:
    info = settings_get(project)
    text = json.dumps(info)
    for key in ("EZVIZ_APP_SECRET", "TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_ID"):
        assert FAKE_SECRETS[key] not in text
    assert FAKE_SECRETS["EZVIZ_APP_KEY"] not in text
    assert info["secrets"]["ezviz_app_key_tail"] == "****" + FAKE_SECRETS["EZVIZ_APP_KEY"][-4:]
    assert [c["effective_snapshot_seconds"] for c in info["cameras"]] == [60, 900]


def test_set_cameras_hours_and_notify(project: Path) -> None:
    info = settings_get(project)
    cams = info["cameras"]
    cams[1]["snapshot_seconds"] = 300
    cams[1]["enabled"] = False
    before = (project / "config.toml").read_text(encoding="utf-8")
    assert settings_set(project, {"cameras": cams, "open_start": "07:00", "macos_notifications": False})["ok"]
    after = (project / "config.toml").read_text(encoding="utf-8")
    raw = tomllib.loads(after)
    assert raw["schedule"]["open_start"] == "07:00" and raw["notify"]["macos"] is False
    assert raw["cameras"][1]["snapshot_seconds"] == 300 and raw["cameras"][1]["enabled"] is False
    assert "enabled" not in raw["cameras"][0]
    comments = [line for line in before.splitlines() if line.strip().startswith("#")]
    assert all(c in after for c in comments)


@pytest.mark.parametrize(
    ("changes", "field"),
    [
        ({"open_start": "13:00"}, "schedule.open_start"),
        ({"retention_days": 0}, "retention_days"),
        ({"data_dir": "."}, "data_dir"),
        ({"bogus": 1}, "bogus"),
    ],
)
def test_invalid_rejected_without_writing(project: Path, changes: dict, field: str) -> None:
    before = (project / "config.toml").read_text(encoding="utf-8")
    with pytest.raises(SettingsError) as err:
        settings_set(project, changes)
    assert err.value.field == field
    assert (project / "config.toml").read_text(encoding="utf-8") == before


def test_snapshot_interval_and_door_rules(project: Path) -> None:
    cams = settings_get(project)["cameras"]
    cams[0]["snapshot_seconds"] = 10
    with pytest.raises(SettingsError, match="≥ 30"):
        settings_set(project, {"cameras": cams})
    cams[0]["snapshot_seconds"] = 60
    cams[0]["enabled"] = False  # tắt camera cửa → không còn camera cửa
    with pytest.raises(SettingsError) as err:
        settings_set(project, {"cameras": cams})
    assert err.value.field == "cameras.door"


def test_telegram_token_only_in_env(project: Path) -> None:
    token = "123456:ABCdefGHIjklMNOpqrSTUvwx_yz"
    assert settings_set(project, {"telegram_bot_token": token})["changed"] == [".env"]
    assert f"TELEGRAM_BOT_TOKEN={token}" in (project / ".env").read_text()
    assert token not in (project / "config.toml").read_text()
    assert (project / ".env").stat().st_mode & 0o777 == 0o600
    with pytest.raises(SettingsError):
        settings_set(project, {"telegram_bot_token": "not a token"})


def test_cli_settings_set_via_stdin(project: Path, monkeypatch, capsys) -> None:
    import io

    monkeypatch.setattr("sys.stdin", io.StringIO('{"retention_days": 7}'))
    assert cli.main(["settings", "set"]) == 0
    assert json.loads(capsys.readouterr().out)["ok"] is True
    monkeypatch.setattr("sys.stdin", io.StringIO('{"retention_days": -1}'))
    assert cli.main(["settings", "set"]) == 2
    assert json.loads(capsys.readouterr().out)["field"] == "retention_days"
    assert cli.main(["settings", "get"]) == 0
    assert json.loads(capsys.readouterr().out)["retention_days"] == 7
