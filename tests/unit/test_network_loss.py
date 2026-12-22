"""Phân biệt Mac mất mạng/ngủ với lỗi của máy chủ khi tự tải video thẻ nhớ."""

from __future__ import annotations

import errno
import socket
from datetime import datetime, timedelta
from types import SimpleNamespace

import httpx
import pytest

from ezviz_monitor import playback
from ezviz_monitor.monitor import auto_playback
from ezviz_monitor.monitor.auto_playback import JobContext, SdRunner
from ezviz_monitor.net import is_offline_error, reachable

START = datetime(2026, 12, 15, 6, 0, tzinfo=playback.ZONE)
END = START + timedelta(minutes=30)


def chained(cause: Exception) -> httpx.ConnectError:
    try:
        try:
            raise cause
        except Exception as exc:
            raise httpx.ConnectError("connect") from exc
    except httpx.ConnectError as exc:
        return exc


@pytest.mark.parametrize("cause,expected", [
    (socket.gaierror(8, "nodename nor servname provided, or not known"), True),
    (OSError(errno.ENETUNREACH, "Network is unreachable"), True),
    (ConnectionRefusedError(errno.ECONNREFUSED, "refused"), False),
    (ConnectionResetError(errno.ECONNRESET, "reset"), False),
])
def test_is_offline_error(cause: Exception, expected: bool) -> None:
    assert is_offline_error(chained(cause)) is expected


def http(handler) -> httpx.Client:  # noqa: ANN001
    return httpx.Client(transport=httpx.MockTransport(handler))


def down(_request: httpx.Request) -> httpx.Response:
    raise httpx.ConnectError("down")


def test_any_http_response_means_online() -> None:
    assert reachable(http(lambda r: httpx.Response(403)), "https://ezviz.test")
    assert not reachable(http(down), "https://ezviz.test")


def runner(handler) -> SdRunner:  # noqa: ANN001
    client = SimpleNamespace(http=http(handler), secrets=SimpleNamespace(ezviz_api_base="https://ezviz.test"))
    return SdRunner(client, 0)


def run(sd: SdRunner, tmp_path) -> JobContext:  # noqa: ANN001
    ctx = JobContext(lambda f, m: None)
    sd(SimpleNamespace(name="C6N"), START, END, tmp_path, ctx)
    return ctx


def test_offline_mac_does_not_open_streams(tmp_path, monkeypatch) -> None:
    monkeypatch.setattr(playback, "run_window", lambda *a: pytest.fail("không được mở luồng khi mất mạng"))
    ctx = JobContext(lambda f, m: None)
    with pytest.raises(playback.PlaybackError):
        runner(down)(SimpleNamespace(name="C6N"), START, END, tmp_path, ctx)
    assert ctx.network_lost


@pytest.mark.parametrize("offline,slept,missing,expected", [
    (False, 0, True, False),   # thiếu do camera/máy chủ: vẫn tính lần thử
    (True, 0, True, True),
    (False, 600, True, True),  # Mac ngủ 10 phút giữa lúc tải
    (True, 600, False, False),  # đủ video thì không có gì phải chờ
])
def test_network_lost_flag(tmp_path, monkeypatch, offline, slept, missing, expected) -> None:
    now = [1000.0]
    monkeypatch.setattr(auto_playback, "time", SimpleNamespace(time=lambda: now[0], monotonic=lambda: 5.0))

    def fake(session, *args):  # noqa: ANN001
        session.offline = offline
        now[0] += slept
        return [dict(start=START, end=END, ok=not missing, new=False, reason="",
                     missing=[(START, END)] if missing else [])]

    monkeypatch.setattr(playback, "run_window", fake)
    assert run(runner(lambda r: httpx.Response(200)), tmp_path).network_lost is expected


def test_download_marks_session_offline_on_dns_failure(tmp_path, monkeypatch) -> None:
    session = playback.PlaybackSession(SimpleNamespace(http=None))
    error = chained(socket.gaierror(8, "nodename nor servname provided, or not known"))

    def broken(*args):  # noqa: ANN001
        raise error

    monkeypatch.setattr(session, "stream", broken)
    *_, reason = playback.download(session, SimpleNamespace(name="C6N"), START, START + timedelta(minutes=5),
                                   tmp_path / "x.flv", lambda f: None)
    assert session.offline and reason == "Mất kết nối khi tải video."
