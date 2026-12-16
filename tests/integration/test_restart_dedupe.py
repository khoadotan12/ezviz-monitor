"""T051: khởi động lại 10 lần liên tiếp không tạo bản ghi hay ảnh trùng (SC-003, US2 kịch bản 2)."""

from __future__ import annotations

from pathlib import Path

from tests.conftest import FakeCloud, read_events
from tests.integration.helpers import start


def test_ten_restarts(make_app, cloud: FakeCloud, clock, project: Path) -> None:
    for t in ("21:00", "21:05", "21:40"):
        cloud.add_alarm("SERIALH3C", f"2026-12-15T{t}:00")
    cloud.add_alarm("SERIALC6N", "2026-12-15T09:00:00")
    counts = []
    for _ in range(10):
        start(make_app(register=False))
        clock.advance(30)
        lines = read_events(project)
        images = list((project / "data/snapshots").rglob("*.jpg"))
        counts.append((len([r for r in lines if r["type"] == "event"]), len({r["id"] for r in lines}), len(images)))
    assert counts[0] == (4, 4, 4)
    assert set(counts) == {counts[0]}
