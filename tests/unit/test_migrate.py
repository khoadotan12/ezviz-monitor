"""T107 (002): chuyển từ LaunchAgent cũ sang app — không đụng dữ liệu, sao lưu plist."""

from __future__ import annotations

import plistlib
from pathlib import Path

import pytest

from ezviz_monitor import launchd


class FakeLaunchctl:
    def __init__(self, loaded: bool) -> None:
        self.loaded = loaded
        self.calls: list[tuple[str, ...]] = []

    def __call__(self, *args: str):
        self.calls.append(args)
        if args[0] == "bootout":
            self.loaded = False
        rc = 0 if (args[0] != "print" or self.loaded) else 113
        out = "state = running" if self.loaded else ""
        return type("R", (), {"returncode": rc, "stdout": out})()


@pytest.fixture
def home(tmp_path: Path, monkeypatch) -> Path:
    monkeypatch.setattr(Path, "home", lambda: tmp_path)
    return tmp_path


def make_helper(home: Path) -> Path:
    project = home / "proj"
    (project / "assets").mkdir(parents=True)
    return launchd.build_app_bundle(project, project / "data", register=False)


def test_migrate_boots_out_and_backs_up(home: Path, monkeypatch) -> None:
    fake = FakeLaunchctl(loaded=True)
    monkeypatch.setattr(launchd, "_launchctl", fake)
    launchd.write_plist(home / "proj", home / "logs")
    make_helper(home)
    data = home / "proj" / "data" / "events.jsonl"
    data.parent.mkdir(parents=True)
    data.write_text("x\n")
    status = launchd.launchagent_status()
    assert status == {"installed": True, "loaded": True, "running": True, "helper_app": True}
    result = launchd.migrate_launchagent(home / "backup")
    assert result["ok"] and result["stopped"] and result["helper_app_removed"]
    assert ("bootout", f"gui/{__import__('os').getuid()}/{launchd.LABEL}") in fake.calls
    assert not launchd.plist_path().exists()
    backup = Path(result["backup"])
    assert backup.parent == home / "backup" and backup.suffix == ".bak"
    assert plistlib.loads(backup.read_bytes())["Label"] == launchd.LABEL
    assert not launchd.app_bundle_path().exists()
    assert data.read_text() == "x\n"


def test_never_removes_real_gui_app(home: Path, monkeypatch) -> None:
    monkeypatch.setattr(launchd, "_launchctl", FakeLaunchctl(loaded=False))
    app = launchd.app_bundle_path() / "Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": launchd.GUI_BUNDLE_ID,
                                                     "CFBundleExecutable": "EZVIZMonitor"}))
    (app / "MacOS/EZVIZMonitor").write_bytes(b"\xcf\xfa\xed\xfe")
    assert not launchd.is_helper_app(launchd.app_bundle_path())
    result = launchd.migrate_launchagent(home / "backup")
    assert result == {"ok": True, "stopped": False, "backup": None, "helper_app_removed": False}
    assert launchd.app_bundle_path().exists()
    assert launchd.gui_app_installed()
