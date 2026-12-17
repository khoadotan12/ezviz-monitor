"""Manual SD export worker. Progress on stdout, shutdown/EOF on stdin, no monitor lock."""
from __future__ import annotations

import argparse
import json
import os
import signal
import shutil
import sqlite3
import subprocess as sp
import sys
import tempfile
import threading
import time
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from contextlib import ExitStack, contextmanager
from datetime import datetime, timedelta
from pathlib import Path
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo

import httpx

from ezviz_monitor.clock import SystemClock
from ezviz_monitor.config import load_config, load_secrets, project_dir, state_dir
from ezviz_monitor.ezviz.client import EzvizClient
from ezviz_monitor.ezviz.errors import EzvizError
from ezviz_monitor.net import http_client

ZONE = ZoneInfo("Asia/Ho_Chi_Minh")
PADDING = timedelta(seconds=4)
CHUNK = timedelta(minutes=5)
MAX_STREAMS = 8


class PlaybackError(Exception):
    pass


class StreamBusy(PlaybackError):
    """The relay did not open a stream. No video has been written yet."""


class Tokens:
    """Read the monitor's cached session if available. Refresh in memory only."""
    def __init__(self):
        self.token = None
        path = state_dir() / "state.db"
        if path.is_file():
            db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)
            try:
                db.row_factory = sqlite3.Row
                row = db.execute("SELECT access_token, area_domain, expire_at_ms FROM token WHERE id=1").fetchone()
                if row:
                    self.token = dict(row)
            finally:
                db.close()

    def get_token(self):
        return self.token

    def save_token(self, access_token, area_domain, expire_at_ms):
        self.token = dict(access_token=access_token, area_domain=area_domain, expire_at_ms=expire_at_ms)


def windows(start, end):
    if end <= start or end.date() != start.date():
        raise PlaybackError("Chọn giờ kết thúc sau giờ bắt đầu trong cùng ngày.")
    while start < end:
        stop = min(start + CHUNK, end)
        yield start, stop
        start = stop


def address(client, camera, start, end, speed=1):
    data = client.call("/api/lapp/v2/live/address/get", deviceSerial=camera.serial,
                       channelNo=camera.channel, type=2, protocol=4, quality=1,
                       startTime=start.strftime("%Y-%m-%d %H:%M:%S"),
                       stopTime=end.strftime("%Y-%m-%d %H:%M:%S"),
                       expireTime=600, supportH265=1,
                       **({"playbackSpeed": str(speed)} if speed > 1 else {})).get("data") or {}
    url = data.get("url", "")
    if urlsplit(url).scheme != "https" or not urlsplit(url).hostname:
        raise PlaybackError("EZVIZ không trả về địa chỉ phát lại HTTPS.")
    return url


def save_tags(blocks, fp, seconds, progress=None):
    """Write only complete FLV tags, stopping on the video clock, not HTTP EOF."""
    buf = bytearray()
    header = False
    first = prev = None
    last_report = -1
    deadline = time.monotonic() + seconds * 2 + 45
    for block in blocks:
        if time.monotonic() > deadline or fp.tell() > (seconds + 10) * 2_000_000:
            raise PlaybackError("Luồng quá chậm hoặc quá lớn.")
        buf.extend(block)
        if not header:
            if len(buf) < 13:
                continue
            if buf[:4] != b"FLV\x01" or int.from_bytes(buf[5:9], "big") != 9:
                raise PlaybackError("Phản hồi không phải video FLV.")
            fp.write(buf[:13])
            del buf[:13]
            header = True
        while len(buf) >= 11:
            size = int.from_bytes(buf[1:4], "big") + 15
            if len(buf) < size:
                break
            if int.from_bytes(buf[size-4:size], "big") != size - 4:
                raise PlaybackError("Dữ liệu FLV bị lỗi.")
            fp.write(buf[:size])
            # EZVIZ repeats the codec configuration (packet type 0, timestamp 0)
            # at keyframes. Only coded frames (packet type 1) advance time.
            if buf[0] == 9 and size >= 17 and buf[12] == 1:
                t = ((buf[7] << 24) + int.from_bytes(buf[4:7], "big")) / 1000
                if first is None:
                    first = t
                if prev is not None and (t - prev > 2 or t < prev - 1):
                    raise PlaybackError("Mốc hình bị gián đoạn. Thử tải khoảng ngắn hơn.")
                prev = t
                if progress and int(t-first) > last_report:
                    last_report = int(t-first)
                    progress(min(1, (t-first) / seconds))
                if t - first >= seconds:
                    return
            del buf[:size]
    got = 0 if prev is None else prev - first
    if got < seconds - 0.25:
        raise PlaybackError(f"Luồng dừng sớm ở {got:.1f}/{seconds:.1f} giây.")


class PlaybackSession:
    """One camera per export. Only the handshake is serialized, never the FLV body."""

    def __init__(self, client, limit=MAX_STREAMS):
        self.client = client
        self.limit = limit
        self.active = 0
        self.speed = 4
        self.stop = threading.Event()
        self.opening = threading.Lock()
        self.capacity = threading.Condition()
        self.encoders = threading.Semaphore(2)

    def check(self):
        if self.stop.is_set():
            raise InterruptedError

    def url(self, cam, start, end):
        # 10001 is also used for unsupported speeds. Never mask the default
        # request's failure, auth errors, offline cameras or quota errors.
        while True:
            self.check()
            try:
                return address(self.client, cam, start, end, self.speed)
            except EzvizError as exc:
                if exc.code != "10001" or self.speed == 1:
                    raise
                self.speed //= 2

    @contextmanager
    def stream(self, cam, start, end):
        with ExitStack() as stack:
            with self.opening:
                with self.capacity:
                    while self.active >= self.limit:
                        self.check()
                        self.capacity.wait(0.25)
                    self.check()
                url = self.url(cam, start, end)
                self.check()
                try:
                    response = stack.enter_context(self.client.http.stream("GET", url, timeout=18))
                    response.raise_for_status()
                except (httpx.TimeoutException, httpx.HTTPStatusError) as exc:
                    if isinstance(exc, httpx.HTTPStatusError) and exc.response.status_code != 503:
                        raise
                    # A busy SD reader can accept the URL but never send headers.
                    # Wait for a slot on retry, keeping successful transfers alive.
                    with self.capacity:
                        self.limit = max(1, min(self.limit, self.active))
                    raise StreamBusy("Chờ luồng quá lâu hoặc camera đang bận.") from exc
                with self.capacity:
                    self.active += 1
            try:
                yield response
            finally:
                with self.capacity:
                    self.active -= 1
                    self.capacity.notify_all()


def download(session, cam, start, end, path, progress):
    # Keep the lead-in and a short tail. SD playback often snaps to the previous keyframe.
    a = max(start.replace(hour=0, minute=0, second=0), start - PADDING)
    b = min(end.replace(hour=23, minute=59, second=59), end + 2 * PADDING, datetime.now(ZONE).replace(microsecond=0))
    target = (end - a).total_seconds() + min(4, (b-end).total_seconds())
    # The relay can time out before the first frame after a previous segment.
    # Retry a fresh signed URL once, never redownload a partial long stream silently.
    for attempt in range(2):
        try:
            with session.stream(cam, a, b) as res:
                session.check()
                with path.open("xb") as out:
                    def blocks():
                        for block in res.iter_bytes():
                            session.check()
                            yield block
                    save_tags(blocks(), out, target, progress)
            return target
        except httpx.HTTPStatusError as e:
            raise PlaybackError(f"Lỗi HTTP {e.response.status_code} khi tải video.") from e
        except (StreamBusy, httpx.TransportError) as e:
            if attempt or (path.exists() and path.stat().st_size):
                if not isinstance(e, (StreamBusy, httpx.TimeoutException)):
                    raise PlaybackError("Mất kết nối khi tải video. Hãy tải lại đoạn này.") from e
                raise PlaybackError("Chờ luồng quá lâu hoặc thẻ thiếu hình ở mốc này.") from e
            path.unlink(missing_ok=True)
            if session.stop.wait(2):
                raise InterruptedError from None


def media_info(path):
    result = sp.run(["ffprobe", "-v", "error", "-select_streams", "v:0",
                     "-show_entries", "stream=codec_name,width,height,duration", "-of", "csv=p=0", str(path)],
                    capture_output=True, timeout=20, text=True)
    row = result.stdout.strip().split(",")
    if result.returncode or len(row) != 4:
        raise PlaybackError("Không đọc được video.")
    codec, w, h, duration = row
    if (int(w), int(h)) == (512, 288):
        raise PlaybackError("Có thể là màn hình lỗi định dạng của EZVIZ.")
    return codec, float(duration) if duration != "N/A" else 0.0


def convert(src, dst, target, session):
    codec, _ = media_info(src)
    if codec not in ("h264", "hevc"):
        raise PlaybackError("Luồng không phải H.264 hoặc H.265.")
    session.check()
    cmd = ["ffmpeg", "-v", "error", "-nostdin", "-xerror", "-i", str(src), "-map", "0:v:0",
           "-an", "-vf", "scale=-2:min(720\\,ih),fps=12", "-c:v", "libx264", "-crf", "23",
           "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-n", str(dst)]
    deadline = time.monotonic() + target * 2 + 60
    with sp.Popen(cmd, stdout=sp.DEVNULL, stderr=sp.DEVNULL) as proc:
        while proc.poll() is None:
            if session.stop.wait(0.2) or time.monotonic() > deadline:
                proc.kill()
                session.check()
                raise PlaybackError("Chuyển video quá thời gian cho phép.")
    if proc.returncode:
        raise PlaybackError("Không giải mã được luồng thẻ nhớ.")
    codec, duration = media_info(dst)
    if codec != "h264" or duration < target - 0.5:
        raise PlaybackError(f"Video bị thiếu, chỉ có {duration:.1f} giây.")
    return duration


def emit(phase, message, progress=0.0):
    print(json.dumps(dict(type="playback", phase=phase, message=message, progress=progress),
                     ensure_ascii=False), flush=True)


def record(session, cam, start, end, dest, report, min_free):
    seconds = (end - start).total_seconds()
    lead = min(4, (start-start.replace(hour=0, minute=0, second=0)).total_seconds())
    tail = min(4, (end.replace(hour=23, minute=59, second=59)-end).total_seconds())
    if dest.exists():
        codec, duration = media_info(dest)
        if codec == "h264" and duration >= seconds + lead + tail - 0.5:
            return "Đã có", duration
        raise PlaybackError("File trùng tên chưa đủ thời lượng. Hãy đổi tên file cũ.")
    if shutil.disk_usage(dest.parent).free < (min_free+1)*1024**3:
        raise PlaybackError("Không đủ chỗ trống để tải và chuyển đổi video.")
    with tempfile.TemporaryDirectory(prefix=".download-", dir=dest.parent) as folder:
        src, dst = Path(folder)/"source.flv", Path(folder)/"out.mp4"
        target = download(session, cam, start, end, src, lambda f: report("Đang tải", f*0.94))
        with session.encoders:
            session.check()
            report("Đang chuyển sang MP4", 0.95)
            duration = convert(src, dst, target, session)
        session.check()
        os.link(dst, dest)  # Atomic publish, never replace another export.
        return "Đã lưu", duration


def export(camera, day, begin, finish):
    project = project_dir()
    cfg = load_config(project)
    cam = next((c for c in cfg.enabled_cameras if c.name == camera), None)
    if not cam:
        raise PlaybackError("Camera không tồn tại hoặc đã tắt trong cài đặt.")
    try:
        start, end = (datetime.strptime(day+" "+t, "%Y-%m-%d %H:%M:%S").replace(tzinfo=ZONE)
                      for t in (begin, finish))
    except ValueError as e:
        raise PlaybackError("Ngày hoặc giờ không hợp lệ.") from e
    if end > datetime.now(ZONE) - 2 * PADDING:
        raise PlaybackError("Chọn đoạn đã ghi xong ít nhất 8 giây trước.")
    parts = list(windows(start, end))
    if not all(shutil.which(tool) for tool in ("ffmpeg", "ffprobe")):
        raise PlaybackError("Cần cài ffmpeg và ffprobe trên Mac (brew install ffmpeg).")
    folder = cfg.data_dir / "playback" / cam.name / start.date().isoformat()
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    free_gb = shutil.disk_usage(folder).free // 1024**3 - cfg.disk.min_free_gb
    # Allow resume even when only previously completed files fit.
    workers = max(1, min(MAX_STREAMS, len(parts), int(free_gb)))
    with http_client(timeout=12) as http:
        client = EzvizClient(load_secrets(project), Tokens(), SystemClock(), http=http)
        session = PlaybackSession(client, workers)
        failures = run_segments(session, cam, parts, folder, cfg.disk.min_free_gb)
    if failures:
        raise PlaybackError("Thiếu " + ", ".join(failures) + ". Tải lại cùng khoảng giờ để thử lại.")
    emit("done", f"{cam.name} · {day} · {begin}–{finish} · Đã có đủ {len(parts)} file MP4.", 1)


def run_segments(session, cam, parts, folder, min_free):
    weights = [(b - a).total_seconds() for a, b in parts]
    total = sum(weights)
    completed = [0.0] * len(parts)
    lock = threading.Lock()
    failures = {}
    finished = 0
    last_update = 0.0

    def report(i, action, fraction, phase="running"):
        nonlocal finished, last_update
        with lock:
            completed[i] = max(completed[i], weights[i] * fraction)
            if phase == "segment":
                finished += 1
            now = time.monotonic()
            if phase == "running" and now - last_update < 0.3:
                return
            last_update = now
            a, b = parts[i]
            status = f"{finished}/{len(parts)} đoạn · {session.active}/{session.limit} luồng"
            if session.active:
                status += f" · yêu cầu {session.speed}×"
            label = f"{cam.name} · {a:%H:%M:%S}–{b:%H:%M:%S}"
            if phase == "running" and session.active:
                label = cam.name
            emit(phase, f"{action} · {label} · {status}", sum(completed) / total)

    def work(i):
        session.check()
        a, b = parts[i]
        dest = folder / f"{cam.name}_{a:%Y%m%d_%H%M%S}-{b:%H%M%S}.mp4"
        report(i, "Kiểm tra", 0)
        return record(session, cam, a, b, dest, lambda action, f: report(i, action, f), min_free)

    stop_scheduling = False
    pending = {}
    next_index = 0
    with ThreadPoolExecutor(max_workers=session.limit) as pool:
        try:
            while pending or next_index < len(parts):
                while len(pending) < session.limit and next_index < len(parts) and not stop_scheduling:
                    pending[pool.submit(work, next_index)] = next_index
                    next_index += 1
                if not pending:
                    break
                done, _ = wait(pending, return_when=FIRST_COMPLETED)
                for future in done:
                    i = pending.pop(future)
                    a, b = parts[i]
                    try:
                        action, duration = future.result()
                    except PlaybackError as exc:
                        failures[i] = f"{a:%H:%M:%S}–{b:%H:%M:%S}"
                        report(i, f"Thiếu đoạn. {exc}", 1, "gap")
                        # Completion order differs from camera time. Let other
                        # in-flight segments finish even after two adjacent gaps.
                        if i - 1 in failures or i + 1 in failures:
                            stop_scheduling = True
                    else:
                        report(i, f"{action} ({duration:.1f}s)", 1, "segment")
        finally:
            session.stop.set()
            for future in pending:
                future.cancel()
    if next_index < len(parts):
        failures[next_index] = f"{parts[next_index][0]:%H:%M:%S}–{parts[-1][1]:%H:%M:%S}"
    return sorted(failures.values())


def watch_parent():
    # The Swift worker only sends shutdown. A closed pipe also means the parent exited.
    try:
        os.read(0, 1)
    finally:
        os.kill(os.getpid(), signal.SIGINT)


def main():
    parser = argparse.ArgumentParser(description="Tải video thẻ nhớ theo giờ Việt Nam")
    parser.add_argument("camera")
    parser.add_argument("date")
    parser.add_argument("start")
    parser.add_argument("end")
    parser.add_argument("--ipc", action="store_true")
    args = parser.parse_args()
    os.umask(0o077)
    try:
        signal.signal(signal.SIGINT, signal.default_int_handler)
        signal.signal(signal.SIGTERM, signal.default_int_handler)
        if args.ipc:
            threading.Thread(target=watch_parent, daemon=True).start()
        export(args.camera, args.date, args.start, args.end)
        return 0
    except KeyboardInterrupt:
        emit("cancelled", "Đã hủy. Các đoạn tải xong vẫn được giữ.")
        return 130
    except PlaybackError as exc:
        emit("error", str(exc))
    except EzvizError as exc:
        emit("error", f"EZVIZ từ chối yêu cầu, mã {exc.code}.")
    except httpx.HTTPError:
        emit("error", "Lỗi kết nối EZVIZ. Kiểm tra mạng rồi thử lại.")
    except Exception as exc:
        # Network and subprocess exceptions may contain a signed URL.
        emit("error", f"Không thể tải video ({type(exc).__name__}). Kiểm tra cấu hình, thẻ nhớ và ổ đĩa.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
