"""T012: đặt tên file media (data-model.md §5)."""

from __future__ import annotations

from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import httpx
import pytest
import respx

from ezviz_monitor.store.media import DownloadError, MediaStore

TZ = ZoneInfo("Asia/Ho_Chi_Minh")
WHEN = datetime(2026, 12, 15, 14, 30, 0, tzinfo=TZ)


def test_names_use_local_time_and_suffix(tmp_path: Path) -> None:
    store = MediaStore(tmp_path)
    first = store.write_bytes(store.reserve("snapshots", "C6N", WHEN, "jpg"), b"a")
    second = store.write_bytes(store.reserve("snapshots", "C6N", WHEN, "jpg"), b"b")
    third = store.write_bytes(store.reserve("snapshots", "C6N", WHEN, "jpg"), b"c")
    assert first == "snapshots/C6N/2026-12-15_14-30-00.jpg"
    assert second == "snapshots/C6N/2026-12-15_14-30-00_2.jpg"
    assert third == "snapshots/C6N/2026-12-15_14-30-00_3.jpg"
    assert not list(tmp_path.rglob("*.part"))


def test_utc_input_is_named_in_local_time(tmp_path: Path) -> None:
    store = MediaStore(tmp_path)
    utc = WHEN.astimezone(ZoneInfo("UTC"))
    path = store.reserve("clips", "C6N", utc.astimezone(TZ), "mp4")
    assert path.name == "2026-12-15_14-30-00.mp4"


@respx.mock
def test_download_ok_and_failure_leaves_no_part(tmp_path: Path) -> None:
    respx.get("https://pics.example/ok.jpg").mock(return_value=httpx.Response(200, content=b"jpeg"))
    respx.get("https://pics.example/bad.jpg").mock(return_value=httpx.Response(500))
    store = MediaStore(tmp_path, httpx.Client())
    rel = store.download("https://pics.example/ok.jpg?token=x", "snapshots", "H3C", WHEN)
    assert rel == "snapshots/H3C/2026-12-15_14-30-00.jpg"
    assert (tmp_path / rel).read_bytes() == b"jpeg"
    with pytest.raises(DownloadError) as err:
        store.download("https://pics.example/bad.jpg?token=SECRETTOK", "snapshots", "H3C", WHEN)
    assert "SECRETTOK" not in str(err.value)
    assert not list(tmp_path.rglob("*.part"))
    assert sorted(p.name for p in (tmp_path / "snapshots/H3C").iterdir()) == ["2026-12-15_14-30-00.jpg"]


@respx.mock
def test_proxy_block_gives_actionable_message(tmp_path: Path) -> None:
    respx.get("https://pmsas1.example:8444/pic/a").mock(return_value=httpx.Response(
        403, headers={"server": "squid/6.9", "x-squid-error": "ERR_ACCESS_DENIED 0"}, text="<html>denied</html>"))
    store = MediaStore(tmp_path, httpx.Client())
    with pytest.raises(DownloadError) as err:
        store.download("https://pmsas1.example:8444/pic/a?c=SECRETTOK", "snapshots", "H3C", WHEN)
    text = str(err.value)
    assert "proxy" in text and "pmsas1.example:8444" in text
    assert "SECRETTOK" not in text
    assert not list(tmp_path.rglob("*.jpg"))
