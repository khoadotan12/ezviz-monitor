import io
import unittest
from datetime import datetime, timedelta
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from ezviz_monitor.playback import ZONE, PlaybackError, address, save_tags, windows

HEADER = bytes.fromhex("464c5601050000000900000000")
START = datetime(2026, 12, 16, 6, 0, tzinfo=ZONE)


@pytest.fixture(autouse=True)
def _slots_outside_output(tmp_path_factory, monkeypatch):
    """Stream slot lock files live in the state dir; keep them out of the export folder under test."""
    monkeypatch.setenv("EZVIZ_MONITOR_STATE_DIR", str(tmp_path_factory.mktemp("state")))


def frame(ms, packet=1):
    payload = bytes([0x1c, packet]) + b"\x00" * 4
    tag = b"\x09" + len(payload).to_bytes(3, "big") + ms.to_bytes(3, "big") + bytes(4) + payload
    return tag + len(tag).to_bytes(4, "big")


class PlaybackTest(unittest.TestCase):
    def test_repeated_headers_and_chunk_boundaries(self):
        media = HEADER + frame(0,0) + frame(0) + frame(1400) + frame(0,0) + frame(2100)
        data = media + b"unfinished"
        out = io.BytesIO()
        save_tags((data[i:i+3] for i in range(0, len(data), 3)), out, 2)
        self.assertEqual(out.getvalue(), media)

    def test_reject_missing_time_and_damaged_response(self):
        for data in (HEADER+frame(0)+frame(5000), HEADER+frame(0), b"bad response "*2,
                     HEADER+frame(0)+frame(1200)[:-2], HEADER+frame(0)[:-1]+b"x"):
            with self.assertRaises(PlaybackError):
                save_tags([data], io.BytesIO(), 2)

    def test_plan_without_alarms(self):
        parts = list(windows(START, START+timedelta(hours=3)))
        self.assertEqual(len(parts), 36)
        self.assertEqual(parts[0][0], START)
        self.assertEqual(parts[-1][1], START+timedelta(hours=3))
        self.assertTrue(all(a[1] == b[0] for a,b in zip(parts, parts[1:], strict=False)))
        with self.assertRaises(PlaybackError):
            list(windows(START, START))

    def test_use_sd_with_hevc(self):
        client = Mock()
        client.call.return_value = {"data":{"url":"https://test.invalid/stream.flv"}}
        address(client, SimpleNamespace(serial="demo", channel=1), START, START+timedelta(seconds=30))
        params = client.call.call_args.kwargs
        self.assertEqual([params[k] for k in ("type","protocol","quality","supportH265")], [2,4,1,1])
        self.assertEqual(params["startTime"],"2026-12-16 06:00:00")
        self.assertEqual(params["stopTime"],"2026-12-16 06:00:30")


def test_cancel_during_download_removes_raw_file(tmp_path, monkeypatch):
    from ezviz_monitor import playback
    import pytest

    def cancel(client, cam, start, end, path, progress):
        path.write_bytes(b"incomplete")
        raise KeyboardInterrupt

    monkeypatch.setattr(playback, "download", cancel)
    with pytest.raises(KeyboardInterrupt):
        playback.record(None, None, START, START+timedelta(seconds=10), tmp_path/"clip.mp4", Mock(), 0)
    assert not list(tmp_path.iterdir())


def test_export_resume_and_no_synthetic_alarms(tmp_path, monkeypatch):
    from ezviz_monitor import playback
    from ezviz_monitor.store.validate import validate

    dest = tmp_path/"playback/C6N/2026-12-16/C6N_20261216_060000-060010.mp4"
    dest.parent.mkdir(parents=True)
    dest.write_bytes(b"existing")
    monkeypatch.setattr(playback, "media_info", lambda p: ("h264", 20))
    assert playback.record(None, None, START, START+timedelta(seconds=10), dest, Mock(), 0)[0] == "Đã có"
    assert dest.read_bytes() == b"existing"
    (tmp_path/"events.jsonl").touch()
    assert validate(tmp_path).ok
    assert not (tmp_path/"events.jsonl").read_bytes()


def test_worker_errors_never_echo_secrets(monkeypatch, capsys):
    from ezviz_monitor import playback
    import sys
    import json

    monkeypatch.setattr(sys, "argv", ["worker", "C6N", "2026-12-16", "06:00:00", "06:01:00"])
    monkeypatch.setattr(playback, "export", Mock(side_effect=ValueError("https://example.com/?signed=abc")))
    assert playback.main() == 1
    output = capsys.readouterr()
    assert json.loads(output.out)["phase"] == "error"
    assert "signed" not in output.out + output.err


def test_three_retries_after_timeout_with_or_without_invalid_bytes(tmp_path, monkeypatch):
    import httpx
    import pytest
    from ezviz_monitor import playback

    address = Mock(return_value="https://test.invalid/temporary.flv")
    monkeypatch.setattr(playback, "address", address)
    transport = httpx.MockTransport(lambda req: httpx.Response(200, content=b"data"))
    with httpx.Client(transport=transport) as http:
        session = playback.PlaybackSession(SimpleNamespace(http=http))
        monkeypatch.setattr(session.stop, "wait", lambda delay: False)
        for partial in (False, True):
            def read(blocks, out, seconds, progress, spans, partial=partial, **kwargs):
                if partial:
                    out.write(b"buffered video")
                raise httpx.ReadTimeout("private-url")

            monkeypatch.setattr(playback, "save_tags", read)
            address.reset_mock()
            with pytest.raises(playback.MissingVideo, match="Chờ luồng"):
                playback.record(session, None, START, START+timedelta(seconds=10),
                                tmp_path/str(partial), Mock(), 0)
            assert address.call_count == 4
            assert not list(tmp_path.iterdir())


def test_speed_negotiated_once_per_camera_job():
    import pytest
    from ezviz_monitor import playback
    from ezviz_monitor.ezviz.errors import error_for

    cam = SimpleNamespace(serial="demo", channel=1)
    end = START + timedelta(seconds=30)
    for accepted, expected in [(4, ["4", "4"]), (2, ["4", "2", "2"]), (1, ["4", "2", None, None])]:
        client = Mock()

        def get_url(path, accepted=accepted, **params):
            if int(params.get("playbackSpeed", 1)) > accepted:
                raise error_for(10001)
            return {"data": {"url": "https://test.invalid/a.flv"}}

        client.call.side_effect = get_url
        session = playback.PlaybackSession(client)
        for _ in range(2):
            session.url(cam, START, end)
        assert session.speed == accepted
        assert [c.kwargs.get("playbackSpeed") for c in client.call.call_args_list] == expected

    client = Mock()
    client.call.side_effect = error_for(10029)
    with pytest.raises(playback.EzvizError):
        playback.PlaybackSession(client).url(cam, START, end)
    client.call.assert_called_once()


def test_eight_parallel_transfers_and_weighted_progress(monkeypatch, tmp_path):
    import threading
    import httpx
    from ezviz_monitor import playback

    # The ninth interval is short. All eight FLV bodies must be readable
    # simultaneously even though the EZVIZ handshakes run one at a time.
    barrier = threading.Barrier(8, timeout=5)
    frames = HEADER + b"".join(frame(1000 * i) for i in range(309))
    events = []
    opened = []
    cam = SimpleNamespace(name="C6N", serial="demo", channel=1)
    parts = list(windows(START, START + timedelta(minutes=40, seconds=10)))

    class Body(httpx.SyncByteStream):
        def __init__(self, n):
            self.n = n

        def __iter__(self):
            if self.n <= 8:
                barrier.wait()
            yield frames

    def respond(req):
        opened.append(req)
        return httpx.Response(200, stream=Body(len(opened)))

    def convert(src, dst, target, session):
        assert src.stat().st_size > 0
        dst.write_bytes(b"complete")
        return target

    monkeypatch.setattr(playback, "convert", convert)
    monkeypatch.setattr(playback, "emit", lambda *args: events.append(args))
    with httpx.Client(transport=httpx.MockTransport(respond)) as http:
        client = Mock(http=http)
        client.call.return_value = {"data": {"url": "https://test.invalid/a.flv"}}
        session = playback.PlaybackSession(client)
        assert not playback.run_segments(session, cam, parts, tmp_path, 0)
    assert len(opened) == 9 and session.active == 0
    assert len(list(tmp_path.glob("*.mp4"))) == 9
    assert not list(tmp_path.glob(".download-*"))
    progress = [e[2] for e in events]
    assert progress == sorted(progress) and progress[-1] == 1
    assert len([e for e in events if e[0] == "segment"]) == 9


def test_relay_limit_does_not_close_other_transfers():
    import httpx
    import pytest
    from ezviz_monitor import playback

    def respond(req):
        if session.active == 3:
            raise httpx.ReadTimeout("busy")
        return httpx.Response(200, content=b"ok")

    with httpx.Client(transport=httpx.MockTransport(respond)) as http:
        client = Mock(http=http)
        client.call.return_value = {"data": {"url": "https://test.invalid/a.flv"}}
        session = playback.PlaybackSession(client)
        cam = SimpleNamespace(serial="demo", channel=1)

        def open_stream():
            return session.stream(cam, START, START + timedelta(minutes=5))

        with open_stream() as a, open_stream() as b, open_stream() as c:
            with pytest.raises(playback.StreamBusy):
                with open_stream():
                    pytest.fail("fourth stream should not start")
            assert session.limit == session.active == 3
            assert all(r.read() == b"ok" for r in (a, b, c))
        assert session.active == 0
        with open_stream():
            assert session.active == 1


def test_parallel_cancel_cleans_all_work_directories(monkeypatch, tmp_path):
    import threading
    import pytest
    from ezviz_monitor import playback

    cam = SimpleNamespace(name="C6N")
    session = playback.PlaybackSession(None, 3)
    parts = list(windows(START, START + timedelta(hours=1)))
    barrier = threading.Barrier(3, timeout=5)

    def cancel(session, cam, start, end, path, progress):
        path.write_bytes(b"incomplete")
        if barrier.wait() == 0:
            raise KeyboardInterrupt
        assert session.stop.wait(3)
        session.check()

    monkeypatch.setattr(playback, "download", cancel)
    with pytest.raises(KeyboardInterrupt):
        playback.run_segments(session, cam, parts, tmp_path, 0)
    assert not list(tmp_path.iterdir())


def test_dropped_connection_marks_only_affected_interval(monkeypatch, tmp_path):
    import httpx
    from ezviz_monitor import playback

    class Dropped(httpx.SyncByteStream):
        def __iter__(self):
            yield HEADER + frame(0)
            raise httpx.RemoteProtocolError("private-url")

    def respond(req):
        return httpx.Response(200, stream=Dropped())

    cam = SimpleNamespace(name="C6N", serial="demo", channel=1)
    parts = list(windows(START, START + timedelta(minutes=10)))
    events = []
    monkeypatch.setattr(playback, "emit", lambda *args: events.append(args))
    saved = tmp_path / "C6N_20261216_060500-061000.mp4"
    saved.write_bytes(b"previously exported")
    monkeypatch.setattr(playback, "media_info", lambda path: ("h264", 308))
    with httpx.Client(transport=httpx.MockTransport(respond)) as http:
        client = Mock(http=http)
        client.call.return_value = {"data": {"url": "https://test.invalid/a.flv"}}
        session = playback.PlaybackSession(client, 2)
        monkeypatch.setattr(session.stop, "wait", lambda delay: False)
        assert playback.run_segments(session, cam, parts, tmp_path, 0) == ["06:00:00–06:05:00"]
        assert client.call.call_count == 4
    assert list(tmp_path.iterdir()) == [saved]
    assert saved.read_bytes() == b"previously exported"
    assert any(e[0] == "gap" for e in events)
    assert "private-url" not in str(events)


def test_gap_keeps_both_sides_retries_only_hole_and_resumes(tmp_path, monkeypatch):
    import httpx
    import pytest
    from ezviz_monitor import playback

    # 4s lead + 30s selected + 4s tail. Missing PTS [14, 24] maps to 06:00:10–20.
    def flv(times):
        return HEADER + b"".join(frame(i * 1000) for i in times)

    data = [flv([*range(15), *range(24, 39)])] + [flv([0])] * 3 + [flv(range(19))]
    def respond(req):
        return httpx.Response(200, content=data.pop(0))

    spans = []
    def convert(src, dst, target, session, span):
        spans.append((span.begin, span.end))
        dst.write_bytes(b"video")
        return target

    monkeypatch.setattr(playback, "convert", convert)
    monkeypatch.setattr(playback, "media_info", lambda p: ("h264", 14))
    cam = SimpleNamespace(name="C6N", serial="demo", channel=1)
    dest = tmp_path/"C6N_20261216_060000-060030.mp4"
    with httpx.Client(transport=httpx.MockTransport(respond)) as http:
        client = Mock(http=http)
        client.call.return_value = {"data": {"url": "https://test.invalid/a.flv"}}
        session = playback.PlaybackSession(client)
        monkeypatch.setattr(session.stop, "wait", lambda delay: False)
        args = (session, cam, START, START+timedelta(seconds=30), dest, Mock(), 0)
        with pytest.raises(playback.MissingVideo) as err:
            playback.record(*args)
        assert err.value.ranges == ["06:00:10–06:00:20"]
        assert spans == [(0, 14), (24, 38)]
        assert not dest.exists()
        assert {p.name for p in tmp_path.iterdir()} == {
            "C6N_20261216_060000-060010_partial.mp4", "C6N_20261216_060020-060030_partial.mp4"}
        assert client.call.call_count == 4
        assert playback.record(*args)[0] == "Đã lưu các phần"
        assert playback.record(*args)[0] == "Đã có các phần"
        assert client.call.call_count == 5
        for call in client.call.call_args_list[1:]:
            assert call.kwargs["startTime"].endswith("06:00:06")
            assert call.kwargs["stopTime"].endswith("06:00:28")


def test_transport_loss_keeps_prefix_and_fetches_tail(tmp_path, monkeypatch):
    import httpx
    from ezviz_monitor import playback

    class Cut(httpx.SyncByteStream):
        def __iter__(self):
            yield HEADER + b"".join(frame(i * 1000) for i in range(11)) + b"truncated"
            raise httpx.RemoteProtocolError("private-url")

    def convert(src, dst, target, session, span):
        assert not src.read_bytes().endswith(b"truncated")
        dst.write_bytes(b"video")
        return target

    monkeypatch.setattr(playback, "convert", convert)
    replies = [httpx.Response(200, stream=Cut()),
               httpx.Response(200, content=HEADER + b"".join(frame(i * 1000) for i in range(23)))]
    with httpx.Client(transport=httpx.MockTransport(lambda req: replies.pop(0))) as http:
        cam = SimpleNamespace(name="C6N", serial="demo", channel=1)
        client = Mock(http=http)
        client.call.return_value = {"data": {"url": "https://test.invalid/a.flv"}}
        session = playback.PlaybackSession(client)
        monkeypatch.setattr(session.stop, "wait", lambda delay: False)
        dest = tmp_path/"C6N_20261216_060000-060020.mp4"
        playback.record(session, cam, START, START+timedelta(seconds=20), dest, Mock(), 0)
        assert client.call.call_count == 2
        assert client.call.call_args.kwargs["startTime"].endswith("06:00:02")
        assert {p.name for p in tmp_path.iterdir()} == {
            "C6N_20261216_060000-060006_partial.mp4", "C6N_20261216_060006-060020_partial.mp4"}


def test_repeated_keyframe_padding_does_not_shrink_a_gap(tmp_path, monkeypatch):
    import pytest
    from ezviz_monitor import playback

    cam = SimpleNamespace(name="C6N")
    session = playback.PlaybackSession(None, 1)
    monkeypatch.setattr(session.stop, "wait", lambda delay: False)
    dest = tmp_path / "C6N_20261216_060000-060020.mp4"
    prefix = tmp_path / "C6N_20261216_060000-060010_partial.mp4"
    prefix.write_bytes(b"saved")
    monkeypatch.setattr(playback, "media_info", lambda path: ("h264", 14))
    fetch = Mock(return_value=(START+timedelta(seconds=6), 18, [playback.Span(0, 5)], "Timeout"))
    monkeypatch.setattr(playback, "download", fetch)
    encoder = Mock()
    monkeypatch.setattr(playback, "convert", encoder)
    with pytest.raises(playback.MissingVideo) as exc:
        playback.record(session, cam, START, START+timedelta(seconds=20), dest, Mock(), 0)
    assert exc.value.ranges == ["06:00:10–06:00:20"]
    assert fetch.call_count == 4
    encoder.assert_not_called()
    assert prefix.read_bytes() == b"saved"


def test_adjacent_failures_do_not_stop_queue(tmp_path, monkeypatch):
    from ezviz_monitor import playback
    cam = SimpleNamespace(name="C6N")
    session = playback.PlaybackSession(None, 1)
    monkeypatch.setattr(session.stop, "wait", lambda delay: False)
    calls = []

    def fetch(session, cam, left, right, src, update):
        calls.append(left.minute)
        if left.minute < 10:
            return left, 308, [], "Camera bận"
        return left - playback.PADDING, 308, [playback.Span(0, 308)], ""

    def convert(src, dst, target, session):
        dst.write_bytes(b"video")
        return target

    monkeypatch.setattr(playback, "download", fetch)
    monkeypatch.setattr(playback, "convert", convert)
    parts = list(windows(START, START + timedelta(minutes=15)))
    assert playback.run_segments(session, cam, parts, tmp_path, 0) == [
        "06:00:00–06:05:00", "06:05:00–06:10:00"]
    assert calls == [0]*4 + [5]*4 + [10]
    assert (tmp_path/"C6N_20261216_061000-061500.mp4").is_file()


def test_real_ffmpeg_does_not_freeze_across_a_timestamp_gap(tmp_path):
    import shutil
    import subprocess
    import pytest
    from ezviz_monitor import playback

    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        pytest.skip("requires ffmpeg and ffprobe")
    src = tmp_path / "jump.flv"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=15:duration=4",
        "-vf", "setpts='PTS+if(gte(T,2),5/TB,0)'", "-fps_mode", "vfr", "-c:v", "libx264",
        "-bf", "0", "-g", "15", str(src),
    ], check=True)
    spans = []
    playback.save_tags([src.read_bytes()], io.BytesIO(), 9, spans=spans)
    assert len(spans) == 2
    for i, span in enumerate(spans):
        dst = tmp_path / f"{i}.mp4"
        duration = playback.convert(src, dst, span.end - span.begin, playback.PlaybackSession(None), span)
        assert 1.8 < duration < 2.1


def test_cancel_retry_keeps_published_prefix(tmp_path, monkeypatch):
    import pytest
    from ezviz_monitor import playback

    cam = SimpleNamespace(name="C6N")
    session = playback.PlaybackSession(None, 1)
    monkeypatch.setattr(session.stop, "wait", lambda delay: True)
    def convert(src, dst, target, session, span):
        dst.write_bytes(b"saved")
        return target

    monkeypatch.setattr(playback, "convert", convert)
    fetch = Mock(return_value=(START-playback.PADDING, 308, [playback.Span(0, 19)], "Timeout"))
    monkeypatch.setattr(playback, "download", fetch)
    with pytest.raises(InterruptedError):
        playback.record(session, cam, START, START+timedelta(minutes=5),
                        tmp_path/"C6N_20261216_060000-060500.mp4", Mock(), 0)
    fetch.assert_called_once()
    assert (tmp_path/"C6N_20261216_060000-060015_partial.mp4").read_bytes() == b"saved"
    assert not list(tmp_path.glob(".download-*"))


def test_read_full_tail_so_keyframe_snap_cannot_cut_the_end():
    from ezviz_monitor import playback

    # 06:00:00–06:00:30 asks for 05:59:56–06:00:38: target 38 s, full window 42 s.
    # A stream that started at an earlier keyframe keeps sending past 38 s.
    long = HEADER + b"".join(frame(i * 1000) for i in range(45))
    out = io.BytesIO()
    assert playback.save_tags([long], out, 42, minimum=38) == 42
    # A stream that ends between the minimum and the full window is accepted.
    short = HEADER + b"".join(frame(i * 1000) for i in range(39))
    assert playback.save_tags([short], io.BytesIO(), 42, minimum=38) == 38
    import pytest
    with pytest.raises(PlaybackError):
        playback.save_tags([HEADER + b"".join(frame(i * 1000) for i in range(30))], io.BytesIO(), 42, minimum=38)


def test_whole_segment_uses_recorded_length(tmp_path, monkeypatch):
    import httpx
    from ezviz_monitor import playback

    lengths = []

    def convert(src, dst, target, session):
        lengths.append(target)
        dst.write_bytes(b"video")
        return target

    monkeypatch.setattr(playback, "convert", convert)
    body = HEADER + b"".join(frame(i * 1000) for i in range(45))
    with httpx.Client(transport=httpx.MockTransport(lambda req: httpx.Response(200, content=body))) as http:
        client = Mock(http=http)
        client.call.return_value = {"data": {"url": "https://test.invalid/a.flv"}}
        session = playback.PlaybackSession(client)
        cam = SimpleNamespace(name="C6N", serial="demo", channel=1)
        dest = tmp_path / "C6N_20261216_060000-060030.mp4"
        assert playback.record(session, cam, START, START + timedelta(seconds=30), dest, Mock(), 0)[0] == "Đã lưu"
    assert lengths == [42]


def test_timeout_after_required_length_is_not_an_error(tmp_path, monkeypatch):
    import httpx
    from ezviz_monitor import playback

    class Stalls(httpx.SyncByteStream):
        def __iter__(self):
            yield HEADER + b"".join(frame(i * 1000) for i in range(39))
            raise httpx.ReadTimeout("private-url")

    with httpx.Client(transport=httpx.MockTransport(lambda req: httpx.Response(200, stream=Stalls()))) as http:
        client = Mock(http=http)
        client.call.return_value = {"data": {"url": "https://test.invalid/a.flv"}}
        session = playback.PlaybackSession(client)
        cam = SimpleNamespace(name="C6N", serial="demo", channel=1)
        origin, target, spans, reason = playback.download(
            session, cam, START, START + timedelta(seconds=30), tmp_path / "s.flv", None)
    assert reason == "" and target == 38 and len(spans) == 1


def test_stale_work_folders_are_removed(tmp_path):
    import os
    from ezviz_monitor import playback

    old = tmp_path / ".download-old"
    old.mkdir()
    (old / "source.flv").write_bytes(b"x")
    fresh = tmp_path / ".download-new"
    fresh.mkdir()
    (fresh / "source.flv").write_bytes(b"x")
    keep = tmp_path / "C6N_20261216_060000-060500.mp4"
    keep.write_bytes(b"video")
    past = 1_000_000
    for path in (old, old / "source.flv"):
        os.utime(path, (past, past))
    playback.remove_stale_work(tmp_path, now=past + 31 * 60)
    assert not old.exists()
    assert fresh.exists() and keep.exists()


def test_abort_closes_open_streams():
    from ezviz_monitor import playback

    session = playback.PlaybackSession(None)
    response = Mock()
    session.responses.add(response)
    session.abort()
    assert session.stop.is_set()
    response.close.assert_called_once()
