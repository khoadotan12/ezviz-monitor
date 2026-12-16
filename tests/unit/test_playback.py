import io
import unittest
from datetime import datetime, timedelta
from types import SimpleNamespace
from unittest.mock import Mock

from ezviz_monitor.playback import ZONE, PlaybackError, address, save_tags, windows

HEADER = bytes.fromhex("464c5601050000000900000000")
START = datetime(2026, 12, 16, 6, 0, tzinfo=ZONE)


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
        self.assertTrue(all(a[1] == b[0] for a,b in zip(parts, parts[1:])))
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


def test_retry_timeout_before_first_frame_only(tmp_path, monkeypatch):
    import httpx
    import pytest
    from ezviz_monitor import playback

    monkeypatch.setattr(playback.time, "sleep", lambda delay: None)
    address = Mock(return_value="https://test.invalid/temporary.flv")
    monkeypatch.setattr(playback, "address", address)
    transport = httpx.MockTransport(lambda req: httpx.Response(200, content=b"data"))
    with httpx.Client(transport=transport) as http:
        client = SimpleNamespace(http=http)
        for partial in (False, True):
            def read(blocks, out, seconds, progress):
                if partial:
                    out.write(b"buffered video")
                raise httpx.ReadTimeout("private-url")

            monkeypatch.setattr(playback, "save_tags", read)
            address.reset_mock()
            with pytest.raises(PlaybackError, match="Chờ luồng"):
                playback.download(client, None, START, START+timedelta(seconds=10),
                                  tmp_path/str(partial), None)
            assert address.call_count == (1 if partial else 2)
