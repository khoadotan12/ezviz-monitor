"""SD export: the manual worker (progress on stdout, shutdown/EOF on stdin, no monitor lock) and the
building blocks reused in-process by the monitor's automatic half-hour downloads (005).

At most MAX_STREAMS relay streams are open at once across every process, manual and automatic,
through lock files in the state directory.
"""
from __future__ import annotations

import argparse
import fcntl
import json
import math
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
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo

import httpx

from ezviz_monitor.clock import SystemClock
from ezviz_monitor.config import load_config, load_secrets, project_dir, state_dir
from ezviz_monitor.ezviz.client import EzvizClient
from ezviz_monitor.ezviz.errors import EzvizError
from ezviz_monitor.net import http_client, is_offline_error

ZONE = ZoneInfo("Asia/Ho_Chi_Minh")
PADDING = timedelta(seconds=4)
CHUNK = timedelta(minutes=5)
MAX_STREAMS = 8
RETRIES = 3
# A work folder untouched this long belongs to a worker that was killed.
STALE_WORK = timedelta(minutes=30)


class PlaybackError(Exception):
    pass


class StreamBusy(PlaybackError):
    """The relay did not open a stream. No video has been written yet."""


class MissingVideo(PlaybackError):
    def __init__(self, missing, reason):
        self.intervals = list(missing)
        self.reason = reason
        self.ranges = [f"{a:%H:%M:%S}–{b:%H:%M:%S}" for a, b in missing]
        super().__init__(f"Đã thử lại {RETRIES} lần. Bỏ qua {', '.join(self.ranges)}. {reason}")


@dataclass
class Span:
    """Interval of uninterrupted video, in seconds relative to the first frame."""
    begin: float
    end: float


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


def save_tags(blocks, fp, seconds, progress=None, spans=None, minimum=None):
    """Write only complete FLV tags, stopping on the video clock, not HTTP EOF.

    Stops once `seconds` of video are written. If the stream ends first, at
    least `minimum` seconds (default `seconds`) must have arrived. Returns the
    length written, measured from the first coded frame.
    """
    need = seconds if minimum is None else minimum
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
            # EZVIZ repeats the codec configuration (packet type 0, timestamp 0)
            # at keyframes. Only coded frames (packet type 1) advance time.
            if buf[0] == 9 and size >= 17 and buf[12] == 1:
                t = ((buf[7] << 24) + int.from_bytes(buf[4:7], "big")) / 1000
                if first is None:
                    first = t
                # A backward clock makes subsequent offsets ambiguous. Keep the
                # valid prefix. Forward gaps can be trimmed out after decoding.
                if prev is not None and t < prev - 1:
                    raise PlaybackError("Đồng hồ video bị đặt lại.")
                gap = prev is not None and t - prev > 2
                if gap and spans is None:
                    raise PlaybackError("Mốc hình bị gián đoạn.")
                if spans is not None:
                    if not spans or gap:
                        spans.append(Span(t-first, t-first))
                    spans[-1].end = max(spans[-1].end, min(seconds, t-first))
                prev = t
                if progress and int(t-first) > last_report:
                    last_report = int(t-first)
                    progress(min(1, (t-first) / seconds))
                if t - first >= seconds:
                    fp.write(buf[:size])
                    return t - first
            fp.write(buf[:size])
            del buf[:size]
    got = 0 if prev is None else prev - first
    if got < need - 0.25:
        raise PlaybackError(f"Luồng dừng sớm ở {got:.1f}/{need:.1f} giây.")
    return got


class GlobalSlots:
    """Cross-process cap on open relay streams: one flock'd lock file per slot.

    The kernel drops a lock when its process dies, so a killed worker never leaks a slot.
    """

    def __init__(self, count=MAX_STREAMS, folder=None):
        self.count = count
        self.folder = Path(folder) if folder else state_dir() / "playback-slots"

    @contextmanager
    def hold(self, stop):
        self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        while True:
            for i in range(self.count):
                fd = os.open(self.folder / f"slot-{i}.lock", os.O_RDWR | os.O_CREAT, 0o600)
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    os.close(fd)
                    continue
                try:
                    yield i
                finally:
                    fcntl.flock(fd, fcntl.LOCK_UN)
                    os.close(fd)
                return
            if stop.wait(0.25):
                raise InterruptedError


class PlaybackSession:
    """One camera per export. Only the handshake is serialized, never the FLV body."""

    def __init__(self, client, limit=MAX_STREAMS, slots=None):
        self.client = client
        self.slots = slots or GlobalSlots()
        self.limit = limit
        self.active = 0
        self.speed = 4
        self.stop = threading.Event()
        self.offline = False  # the Mac itself lost its network during this session
        self.opening = threading.Lock()
        self.capacity = threading.Condition()
        self.encoders = threading.Semaphore(2)
        self.responses = set()

    def abort(self):
        """Stop every worker, closing open streams so a stalled read ends now."""
        self.stop.set()
        with self.capacity:
            responses = list(self.responses)
        for response in responses:
            try:
                response.close()
            except Exception:
                pass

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
                # Shared with the other process (manual worker or monitor). Released with the stream.
                stack.enter_context(self.slots.hold(self.stop))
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
                    self.responses.add(response)
            try:
                yield response
            finally:
                with self.capacity:
                    self.active -= 1
                    self.responses.discard(response)
                    self.capacity.notify_all()


def download(session, cam, start, end, path, progress):
    # Keep the lead-in and a short tail. SD playback often snaps to the previous keyframe.
    a = max(start.replace(hour=0, minute=0, second=0), start - PADDING)
    b = min(end.replace(hour=23, minute=59, second=59), end + 2 * PADDING, datetime.now(ZONE).replace(microsecond=0))
    target = (end - a).total_seconds() + min(4, (b-end).total_seconds())
    # The relay can start at a keyframe before `a`, shifting the whole file
    # earlier. Read the full requested tail so the end of the interval stays
    # inside the file, and accept a stream that ends anywhere after `target`.
    full = max(target, (b - a).total_seconds())
    spans = []
    reason = ""
    recorded = target
    try:
        with session.stream(cam, a, b) as res:
            session.check()
            with path.open("xb") as out:
                def blocks():
                    for block in res.iter_bytes():
                        session.check()
                        yield block
                recorded = save_tags(blocks(), out, full, progress, spans, minimum=target)
    except httpx.HTTPStatusError as exc:
        reason = f"HTTP {exc.response.status_code} khi tải video."
    except httpx.TimeoutException:
        # A relay that stays open after the last frame is fine once the
        # required length has arrived without a gap.
        if len(spans) == 1 and spans[0].begin == 0 and spans[0].end >= target - 0.25:
            recorded = spans[0].end
        else:
            reason = "Chờ luồng quá lâu."
    except httpx.HTTPError as exc:
        if is_offline_error(exc):
            session.offline = True
        reason = "Mất kết nối khi tải video."
    except EzvizError as exc:
        reason = f"EZVIZ từ chối yêu cầu, mã {exc.code}."
    except PlaybackError as exc:
        reason = str(exc)
    if len(spans) > 1 and not reason:
        reason = "Mốc hình bị gián đoạn."
    return a, (recorded if not reason else target), spans, reason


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


def convert(src, dst, target, session, span=None):
    codec, _ = media_info(src)
    if codec not in ("h264", "hevc"):
        raise PlaybackError("Luồng không phải H.264 hoặc H.265.")
    session.check()
    # Trim before imposing a constant frame rate. Otherwise ffmpeg fills a
    # camera gap with copies of the last frame and hides the missing time.
    trim = "" if span is None else f"trim=start={span.begin}:end={span.end + 0.001},setpts=PTS-STARTPTS,"
    # trim's EOF timestamp can be the first frame AFTER a gap. Bound the
    # encoded output as well so fps cannot hold the last frame until then.
    cmd = ["ffmpeg", "-v", "error", "-nostdin", "-xerror", "-i", str(src), "-t", str(target), "-map", "0:v:0",
           "-an", "-vf", trim + "scale=-2:min(720\\,ih),fps=12", "-c:v", "libx264", "-crf", "23",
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
    if codec != "h264" or abs(duration - target) > 0.5:
        raise PlaybackError(f"Thời lượng video không đúng ({duration:.1f}/{target:.1f} giây).")
    return duration


def emit(phase, message, progress=0.0):
    print(json.dumps(dict(type="playback", phase=phase, message=message, progress=progress),
                     ensure_ascii=False), flush=True)


def record(session, cam, start, end, dest, report, min_free):
    seconds = (end - start).total_seconds()
    lead = min(4, (start-start.replace(hour=0, minute=0, second=0)).total_seconds())
    tail = min(4, (end.replace(hour=23, minute=59, second=59)-end).total_seconds())
    if dest.exists():
        try:
            codec, duration = media_info(dest)
        except (sp.TimeoutExpired, ValueError) as exc:
            raise PlaybackError("Không kiểm tra được file cũ. Giữ nguyên file này.") from exc
        if codec == "h264" and duration >= seconds + lead + tail - 0.5:
            return "Đã có", duration
        raise PlaybackError("File trùng tên chưa đủ thời lượng. Hãy đổi tên file cũ.")
    missing = [(start, end)]
    for left, right in saved_parts(dest, start, end):
        missing = subtract(missing, left, right)
    if not missing:
        return "Đã có các phần", seconds

    def progress():
        return 1 - sum((y-x).total_seconds() for x, y in missing) / seconds

    reason = ""
    for attempt in range(RETRIES + 1):
        if attempt:
            report(f"Thử lại {attempt}/{RETRIES}", progress())
            if session.stop.wait(2 ** (attempt-1)):
                raise InterruptedError
        # Each round only requests holes left by previous attempts. A short
        # successful prefix must never reset the retry budget.
        for left, right in list(missing):
            if shutil.disk_usage(dest.parent).free < (min_free+1)*1024**3:
                raise PlaybackError("Không đủ chỗ trống để tải và chuyển đổi video.")
            with tempfile.TemporaryDirectory(prefix=".download-", dir=dest.parent) as folder:
                src = Path(folder) / "source.flv"
                base = progress()
                weight = (right-left).total_seconds() / seconds

                def update(f, attempt=attempt, base=base, weight=weight):
                    report("Đang tải" if not attempt else f"Thử lại {attempt}/{RETRIES}",
                           base + weight * f * 0.94)

                origin, target, spans, error = download(session, cam, left, right, src, update)
                session.check()
                reason = error or reason
                whole = not error and left == start and right == end
                for i, span in enumerate(spans):
                    # Keep the extra keyframe padding in the file but only
                    # count whole seconds inside the requested interval.
                    begin = max(left, origin + timedelta(seconds=math.ceil(span.begin)))
                    finish = min(right, origin + timedelta(seconds=math.floor(span.end)))
                    if begin >= finish:
                        continue
                    # On a failed repair the relay can repeat the same lead-in
                    # keyframe a few seconds earlier. Don't advance the bounds
                    # of an existing hole based solely on that overlap.
                    if (error and finish - begin <= PADDING
                            and ((begin == left and left > start) or (finish == right and right < end))):
                        continue
                    dst = Path(folder) / f"part-{i}.mp4"
                    out = dest if whole else dest.with_name(
                        f"{cam.name}_{begin:%Y%m%d_%H%M%S}-{finish:%H%M%S}_partial.mp4")
                    try:
                        report("Đang chuyển sang MP4", progress())
                        duration = publish(session, src, dst, out, target, None if whole else span)
                    except FileExistsError:
                        reason = "File trùng tên, giữ nguyên bản đã lưu."
                        continue
                    except (PlaybackError, sp.TimeoutExpired) as exc:
                        reason = str(exc) if isinstance(exc, PlaybackError) else "Chuyển video quá hạn."
                        continue
                    if whole:
                        return "Đã lưu", duration
                    missing = subtract(missing, begin, finish)
                    report(f"Đã giữ {begin:%H:%M:%S}–{finish:%H:%M:%S}", progress(), "partial")
        if not missing:
            return "Đã lưu các phần", seconds
    raise MissingVideo(missing, reason)


def publish(session, src, dst, out, target, span):
    with session.encoders:
        session.check()
        if span is None:
            duration = convert(src, dst, target, session)
        else:
            duration = convert(src, dst, span.end - span.begin, session, span)
    session.check()
    os.link(dst, out)  # Publish verified MP4s without replacing other exports.
    return duration


def subtract(intervals, begin, finish):
    remaining = []
    for left, right in intervals:
        if finish <= left or begin >= right:
            remaining.append((left, right))
            continue
        if left < begin:
            remaining.append((left, begin))
        if finish < right:
            remaining.append((finish, right))
    return remaining


def saved_parts(dest, start, end):
    """Verified MP4s already covering part of [start, end): partial files and whole exports with
    other boundaries (for example a manual 08:01:30–08:06:30 export inside an automatic window)."""
    prefix = dest.stem.rsplit("_", 1)[0] + "_"
    for path in sorted(dest.parent.glob(prefix + "*.mp4")):
        if path == dest or path.is_symlink() or not path.is_file():
            continue
        stem = path.name[len(prefix):-len(".mp4")]
        if stem.endswith("_partial"):
            stem = stem[:-len("_partial")]
        elif not stem.replace("-", "").isdigit():
            continue  # samples and unknown names never count as coverage
        try:
            stamps = stem.split("-")
            a, b = (datetime.combine(start.date(), datetime.strptime(t, "%H%M%S").time(), ZONE)
                    for t in stamps)
            if a < b and a < end and b > start:
                codec, duration = media_info(path)
                if codec == "h264" and duration >= (b-a).total_seconds() - 0.5:
                    yield a, b
        except (ValueError, PlaybackError, sp.TimeoutExpired):
            continue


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
    remove_stale_work(folder)
    free_gb = shutil.disk_usage(folder).free // 1024**3 - cfg.disk.min_free_gb
    # Allow resume even when only previously completed files fit.
    workers = max(1, min(MAX_STREAMS, len(parts), int(free_gb)))
    with http_client(timeout=12) as http:
        client = EzvizClient(load_secrets(project), Tokens(), SystemClock(), http=http)
        session = PlaybackSession(client, workers)
        failures = run_segments(session, cam, parts, folder, cfg.disk.min_free_gb)
    if failures:
        raise PlaybackError(f"Đã xử lý xong. Bỏ qua {len(failures)} khoảng còn thiếu. "
                            "Xem chi tiết trong Các khoảng bị thiếu.")
    emit("done", f"{cam.name} · {day} · {begin}–{finish} · Đã có đủ {len(parts)} khoảng video.", 1)


def remove_stale_work(folder, now=None):
    """Delete `.download-*` folders left by a worker that was killed (SIGKILL, crash)."""
    now = time.time() if now is None else now
    for work in folder.glob(".download-*"):
        if work.is_symlink() or not work.is_dir():
            continue
        try:
            newest = max([work.stat().st_mtime] + [p.stat().st_mtime for p in work.iterdir()])
        except OSError:
            continue
        if now - newest > STALE_WORK.total_seconds():
            shutil.rmtree(work, ignore_errors=True)


def run_segments(session, cam, parts, folder, min_free, notify=None, outcomes=None):
    """Download `parts` with bounded workers. Returns the missing ranges as text.

    `notify(phase, message, progress)` defaults to stdout JSON (manual worker only). `outcomes`, if
    given, receives one dict per part: start, end, ok, new (a file was written), missing intervals.
    """
    notify = notify or emit
    weights = [(b - a).total_seconds() for a, b in parts]
    total = sum(weights)
    completed = [0.0] * len(parts)
    lock = threading.Lock()
    failures = []
    finished = 0
    last_update = 0.0

    def report(i, action, fraction, phase="running"):
        nonlocal finished, last_update
        with lock:
            completed[i] = max(completed[i], weights[i] * fraction)
            if phase in ("segment", "gap"):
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
            if phase == "running" and action == "Đang tải" and session.active:
                label = cam.name
            notify(phase, f"{action} · {label} · {status}", sum(completed) / total)

    wrote = set()

    def work(i):
        session.check()
        a, b = parts[i]
        dest = folder / f"{cam.name}_{a:%Y%m%d_%H%M%S}-{b:%H%M%S}.mp4"
        report(i, "Kiểm tra", 0)

        def segment_report(action, f, phase="running"):
            if phase == "partial":
                wrote.add(i)
            report(i, action, f, phase)
        return record(session, cam, a, b, dest, segment_report, min_free)

    pending = {}
    next_index = 0
    with ThreadPoolExecutor(max_workers=session.limit) as pool:
        try:
            while pending or next_index < len(parts):
                while len(pending) < session.limit and next_index < len(parts):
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
                        failures.extend(exc.ranges if isinstance(exc, MissingVideo)
                                        else [f"{a:%H:%M:%S}–{b:%H:%M:%S}"])
                        if outcomes is not None:
                            outcomes.append(dict(start=a, end=b, ok=False, new=i in wrote, reason=str(exc),
                                                 missing=exc.intervals if isinstance(exc, MissingVideo)
                                                 else [(a, b)]))
                        report(i, str(exc), 1, "gap")
                    else:
                        if outcomes is not None:
                            outcomes.append(dict(start=a, end=b, ok=True, missing=[], reason="",
                                                 new=i in wrote or action.startswith("Đã lưu")))
                        report(i, f"{action} ({duration:.1f}s)", 1, "segment")
        finally:
            session.abort()
            for future in pending:
                future.cancel()
    return sorted(failures)


def run_window(session, cam, start, end, folder, min_free, notify):
    """Download one automatic window in-process (005). Never prints: `notify` gets the progress.

    Returns per-segment outcomes (see run_segments). Raises InterruptedError when the session stops.
    """
    if not all(shutil.which(tool) for tool in ("ffmpeg", "ffprobe")):
        raise PlaybackError("Cần cài ffmpeg và ffprobe trên Mac (brew install ffmpeg).")
    parts = list(windows(start, end))
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    remove_stale_work(folder)
    outcomes = []
    run_segments(session, cam, parts, folder, min_free, notify=notify, outcomes=outcomes)
    return sorted(outcomes, key=lambda o: o["start"])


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
