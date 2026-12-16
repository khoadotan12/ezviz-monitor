"""T039: plist LaunchAgent (R9)."""

from __future__ import annotations

from pathlib import Path

import os
import plistlib
import shutil

from ezviz_monitor.launchd import ICON_NAME, LABEL, build_app_bundle, build_plist


def test_plist(tmp_path: Path) -> None:
    project = tmp_path / "proj"
    plist = build_plist(project, tmp_path / "logs")
    assert plist["Label"] == LABEL
    assert plist["RunAtLoad"] is True and plist["KeepAlive"] is True and plist["ThrottleInterval"] == 30
    assert plist["WorkingDirectory"] == str(project)
    assert plist["ProgramArguments"] == [str(project / ".venv/bin/python"), "-m", "ezviz_monitor", "run"]
    assert "/opt/homebrew/bin" in plist["EnvironmentVariables"]["PATH"].split(":")
    assert plist["StandardErrorPath"].endswith("agent.err.log")
    assert plist["AssociatedBundleIdentifiers"] == [LABEL]


def test_app_bundle_has_icon(tmp_path: Path) -> None:
    project = tmp_path / "proj"
    (project / "assets").mkdir(parents=True)
    repo_icon = Path(__file__).resolve().parents[2] / "assets" / f"{ICON_NAME}.icns"
    shutil.copyfile(repo_icon, project / "assets" / f"{ICON_NAME}.icns")
    dest = build_app_bundle(project, project / "data", dest=tmp_path / "EZVIZ Monitor.app", register=False)
    info = plistlib.loads((dest / "Contents/Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == LABEL and info["CFBundleName"] == "EZVIZ Monitor"
    assert info["CFBundleIconFile"] == ICON_NAME and info["LSUIElement"] is True
    assert (dest / "Contents/Resources" / f"{ICON_NAME}.icns").read_bytes() == repo_icon.read_bytes()
    exe = dest / "Contents/MacOS/ezviz-monitor"
    assert os.access(exe, os.X_OK) and str(project / "data") in exe.read_text()
    build_app_bundle(project, project / "data", dest=dest, register=False)  # chạy lại thì thay thế
    assert not (tmp_path / "EZVIZ Monitor.app.tmp").exists()
