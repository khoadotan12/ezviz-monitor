"""T039: plist LaunchAgent (R9)."""

from __future__ import annotations

from pathlib import Path

from ezviz_monitor.launchd import LABEL, build_plist


def test_plist(tmp_path: Path) -> None:
    project = tmp_path / "proj"
    plist = build_plist(project, tmp_path / "logs")
    assert plist["Label"] == LABEL
    assert plist["RunAtLoad"] is True and plist["KeepAlive"] is True and plist["ThrottleInterval"] == 30
    assert plist["WorkingDirectory"] == str(project)
    assert plist["ProgramArguments"] == [str(project / ".venv/bin/python"), "-m", "ezviz_monitor", "run"]
    assert "/opt/homebrew/bin" in plist["EnvironmentVariables"]["PATH"].split(":")
    assert plist["StandardErrorPath"].endswith("agent.err.log")
