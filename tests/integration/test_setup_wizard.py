"""T038: lệnh setup với cloud giả và input giả (US1 kịch bản 2–5, 9)."""

from __future__ import annotations

import tomllib
from pathlib import Path
from types import SimpleNamespace

import pytest

from ezviz_monitor import cli
from ezviz_monitor.setup_wizard import SetupWizard, replace_cameras_block
from tests.conftest import FAKE_SECRETS, FakeCloud, write_env


class FakeLaunchd:
    def __init__(self) -> None:
        self.calls: list[str] = []

    def plist_path(self) -> Path:
        return Path("/nonexistent/plist")

    def is_loaded(self) -> bool:
        return False

    def build_app_bundle(self, project, data_dir):
        self.calls.append("app")

    def write_plist(self, project, logs):
        self.calls.append("write")

    def start(self):
        self.calls.append("start")

    def restart(self):
        self.calls.append("restart")

    def wait_for_heartbeat(self, data_dir, since, logs):
        return SimpleNamespace(ok=True, message="ok")


def wizard(project: Path, answers: list[str], clock, out: list[str], launchd=None) -> SetupWizard:
    feed = iter(answers)
    return SetupWizard(
        project, clock=clock, input_fn=lambda prompt: next(feed), getpass_fn=lambda prompt: "ABCDEF",
        out=out.append, launchd_module=launchd or FakeLaunchd(),
    )


@pytest.fixture
def fresh_project(project: Path) -> Path:
    (project / "config.toml").unlink()
    write_env(project, TELEGRAM_CHAT_ID="")
    (project / "config.example.toml").write_text(
        (Path(__file__).resolve().parents[2] / "config.example.toml").read_text(encoding="utf-8"), encoding="utf-8"
    )
    return project


def test_full_setup_by_index(fresh_project: Path, cloud: FakeCloud, clock) -> None:
    cloud.devices.append({"deviceSerial": "SERIALKHO", "deviceName": "Kho", "deviceType": "CS-C6N", "status": 0,
                          "isEncrypt": 0})
    out: list[str] = []
    launchd = FakeLaunchd()
    answers = [
        "1,2",        # chọn camera
        "",           # tên mặc định Cua_truoc
        "H3C",        # tên cho Quầy thu ngân
        "Cua_truoc",  # camera cửa
        "Cửa chính",  # mô tả
        "y",          # tắt mã hoá H3C
        "",           # Enter sau khi nhắn /start
        "",           # bật tự chạy (mặc định Y)
    ]
    assert wizard(fresh_project, answers, clock, out, launchd).run() == 0
    text = "\n".join(out)
    assert "tài khoản có 3 camera" in text and "Kho" in text  # liệt kê toàn bộ
    assert "****abcd" in text and FAKE_SECRETS["EZVIZ_APP_KEY"] not in text
    raw = tomllib.loads((fresh_project / "config.toml").read_text(encoding="utf-8"))
    assert [(c["name"], c["serial"], c["door"]) for c in raw["cameras"]] == [
        ("Cua_truoc", "SERIALC6N", True), ("H3C", "SERIALH3C", False)]
    assert raw["cameras"][0]["door_description"] == "Cửa chính"
    assert "# giờ mở cửa = khung đếm khách" in (fresh_project / "config.toml").read_text(encoding="utf-8")
    assert "Đã tắt mã hoá video của H3C" in text
    assert "TELEGRAM_CHAT_ID=987654321" in (fresh_project / ".env").read_text()
    assert "987654321" not in text
    assert "sendMessage" in cloud.telegram_methods()
    assert launchd.calls == ["app", "write", "start"]
    assert "Sẵn sàng." in text


def test_select_by_serial_and_reject_unknown(fresh_project: Path, cloud: FakeCloud, clock) -> None:
    out: list[str] = []
    answers = ["SERIALXXX", "serialc6n", "", "", "Cửa", "n"]
    rc = wizard(fresh_project, answers, clock, out).run("cameras")
    assert rc == 0
    assert any("'SERIALXXX' không phải" in line for line in out)
    raw = tomllib.loads((fresh_project / "config.toml").read_text(encoding="utf-8"))
    assert [c["serial"] for c in raw["cameras"]] == ["SERIALC6N"]


def test_wrong_key_exits_3_without_secret(project: Path, cloud: FakeCloud, clock) -> None:
    cloud.next_codes["/api/lapp/token/get"] = ["10030"]
    out: list[str] = []
    assert wizard(project, [], clock, out).run() == 3
    text = "\n".join(out)
    assert "không khớp" in text
    assert FAKE_SECRETS["EZVIZ_APP_SECRET"] not in text


def test_no_cameras_in_developer_account(project: Path, cloud: FakeCloud, clock) -> None:
    cloud.devices.clear()
    out: list[str] = []
    assert wizard(project, [], clock, out).run() == 1
    assert "không thấy camera nào" in "\n".join(out)


def test_rerun_shows_current_and_keeps_data(project: Path, cloud: FakeCloud, clock) -> None:
    data = project / "data"
    data.mkdir()
    (data / "events.jsonl").write_text('{"id":"x"}\n')
    out: list[str] = []
    answers = ["", "", "", "", "Cửa chính mới", "n"]  # Enter giữ lựa chọn và tên hiện tại
    assert wizard(project, answers, clock, out).run("cameras") == 0
    raw = tomllib.loads((project / "config.toml").read_text(encoding="utf-8"))
    assert [c["name"] for c in raw["cameras"]] == ["C6N", "H3C"]
    assert raw["cameras"][0]["door_description"] == "Cửa chính mới"
    assert (data / "events.jsonl").read_text() == '{"id":"x"}\n'


def test_replace_cameras_block_keeps_other_lines() -> None:
    text = 'data_dir = "data"  # chú thích\n\n[[cameras]]\nname = "A"\nserial = "1"\n\n[disk]\nmin_free_gb = 5\n'
    out = replace_cameras_block(text, [{"name": "B", "serial": "2", "door": True}])
    assert 'data_dir = "data"  # chú thích' in out and "[disk]" in out and 'name = "B"' in out
    assert 'name = "A"' not in out
    assert tomllib.loads(out)["disk"]["min_free_gb"] == 5


def test_cli_setup_section_telegram_without_token(project: Path, cloud: FakeCloud, capsys) -> None:
    write_env(project, TELEGRAM_BOT_TOKEN="", TELEGRAM_CHAT_ID="")
    assert cli.main(["setup", "--section", "telegram"]) == 0
    assert "@BotFather" in capsys.readouterr().out
