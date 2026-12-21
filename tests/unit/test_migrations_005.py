"""005: cập nhật workspace có sẵn (giờ mở cửa 06–13, H3C 300 giây), đúng một lần, giữ mọi thứ khác."""

from __future__ import annotations

from pathlib import Path

from ezviz_monitor.clock import FakeClock
from ezviz_monitor.config import load_config, parse_config
from ezviz_monitor.migrations import migrate_workspace, plan_005
from ezviz_monitor.store.state import StateDB

OLD = """\
# Thư mục dữ liệu đưa cho ChatGPT.
data_dir = "data"

[schedule]
open_start = "06:00"          # giờ mở cửa
open_end = "12:00"
door_snapshot_seconds = 60    # camera cửa

[[cameras]]
name = "C6N"
serial = "SERIAL-C6N-REAL"
door = true
door_description = "Cửa chính"

[[cameras]]
name = "H3C"
serial = "SERIAL-H3C-REAL"
channel = 1
door = false

[[cameras]]
name = "Kho"
serial = "SERIAL-KHO"
enabled = false
"""


def project(tmp_path: Path, text: str = OLD) -> Path:
    tmp_path.joinpath("config.toml").write_text(text, encoding="utf-8")
    return tmp_path


def test_plan_changes_only_hours_and_h3c(tmp_path: Path) -> None:
    after, changes = plan_005(OLD)
    assert changes == ["schedule.open_end 12:00 → 13:30", "H3C.snapshot_seconds = 300"]
    assert 'open_end = "13:30"' in after and "# giờ mở cửa" in after and "# camera cửa" in after
    assert after.count("\nsnapshot_seconds = 300") == 1
    cfg = parse_config(__import__("tomllib").loads(after), tmp_path)
    assert [c.serial for c in cfg.cameras] == ["SERIAL-C6N-REAL", "SERIAL-H3C-REAL", "SERIAL-KHO"]
    assert cfg.camera("H3C").snapshot_interval(cfg.schedule) == 300
    assert cfg.camera("C6N").snapshot_interval(cfg.schedule) == 60
    assert cfg.camera("Kho").snapshot_seconds is None and not cfg.camera("Kho").enabled


def test_runs_once_and_respects_later_edits(tmp_path: Path) -> None:
    proj = project(tmp_path)
    clock = FakeClock("2026-12-20T08:00:00")
    state = StateDB(tmp_path / "state.db", today="2026-12-20")
    assert migrate_workspace(proj, state, clock, dry_run=True)
    assert 'open_end = "12:00"' in (proj / "config.toml").read_text()  # thử thì không ghi
    assert migrate_workspace(proj, state, clock)
    assert load_config(proj).schedule.open_end.strftime("%H:%M") == "13:30"
    # Người dùng đặt lại 12:00 và H3C 15 phút: lần khởi động sau không ghi đè.
    text = (proj / "config.toml").read_text().replace('open_end = "13:30"', 'open_end = "12:00"')
    text = text.replace("snapshot_seconds = 300", "snapshot_seconds = 900")
    (proj / "config.toml").write_text(text)
    assert migrate_workspace(proj, state, clock) == []
    cfg = load_config(proj)
    assert cfg.schedule.open_end.strftime("%H:%M") == "12:00" and cfg.camera("H3C").snapshot_seconds == 900
    state.close()


def test_custom_hours_and_existing_override_untouched(tmp_path: Path) -> None:
    text = OLD.replace('open_end = "12:00"', 'open_end = "11:30"').replace(
        "channel = 1\ndoor = false", "channel = 1\ndoor = false\nsnapshot_seconds = 120")
    after, changes = plan_005(text)
    assert changes == [] and after == text


def test_default_open_end_is_13(tmp_path: Path) -> None:
    text = OLD.replace('open_end = "12:00"\n', "")
    cfg = parse_config(__import__("tomllib").loads(text), tmp_path)
    assert cfg.schedule.open_end.strftime("%H:%M") == "13:30"
    assert cfg.media_retention_hours == 72 and cfg.playback.auto
    assert all(c.auto_playback for c in cfg.cameras)


def test_settings_round_trip_for_playback_and_retention(tmp_path: Path) -> None:
    from ezviz_monitor.settings_io import settings_get, settings_set

    proj = project(tmp_path)
    before = settings_get(proj)
    assert before["media_retention_hours"] == 72 and before["playback_auto"] is True
    assert all(c["auto_playback"] for c in before["cameras"])
    cams = before["cameras"]
    cams[1]["auto_playback"] = False
    settings_set(proj, {"cameras": cams, "media_retention_hours": 48})
    after = settings_get(proj)
    assert [c["auto_playback"] for c in after["cameras"]] == [True, False, True]
    assert after["media_retention_hours"] == 48
    assert [c["serial"] for c in after["cameras"]] == ["SERIAL-C6N-REAL", "SERIAL-H3C-REAL", "SERIAL-KHO"]
