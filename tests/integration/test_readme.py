"""T069: README_for_ChatGPT.md (FR-028)."""

from __future__ import annotations

from pathlib import Path

from ezviz_monitor.clock import FakeClock
from ezviz_monitor.config import load_config
from ezviz_monitor.monitor.daily import write_readme


def test_readme_filled_from_config(project: Path, clock: FakeClock) -> None:
    path = write_readme(load_config(project), clock.tz)
    text = path.read_text(encoding="utf-8")
    assert path == project / "data/README_for_ChatGPT.md"
    assert "06:00–12:00" in text and "Asia/Ho_Chi_Minh" in text
    assert "**C6N** — Cửa chính" in text and "Camera khác: H3C" in text
    assert "dòng cuối cùng" in text
    assert "{" not in text
    assert not list((project / "data").glob("*.tmp"))
