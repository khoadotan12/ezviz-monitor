"""Clip khi có người ở cửa (US7): cửa sổ clip (data-model.md §6), ghi bằng ffmpeg (R7), bản ghi `video_clip`."""

from __future__ import annotations

import logging
import os
import shutil
import subprocess
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any, Callable

from ezviz_monitor.clock import Clock, date_str, iso, parse_iso
from ezviz_monitor.config import Camera, Config
from ezviz_monitor.ezviz.client import EzvizClient
from ezviz_monitor.ezviz.errors import EzvizError
from ezviz_monitor.logging_setup import redact
from ezviz_monitor.monitor.modes import CUSTOMER_COUNT, Modes
from ezviz_monitor.store.events_log import EventsLog, build_record
from ezviz_monitor.store.media import MediaStore

log = logging.getLogger(__name__)

ALARM_PREFIX = "ezviz-"
MIN_RECORDED_RATIO = 0.5  # ghi được dưới nửa thời lượng thì coi là lỗi
FFMPEG_TIMEOUT_FACTOR = 4


# ------------------------------------------------------------------ cửa sổ clip


@dataclass
class ClipWindow:
    start: datetime
    end: datetime
    alarm_ids: list[str] = field(default_factory=list)

    @property
    def seconds(self) -> float:
        return (self.end - self.start).total_seconds()


Interval = tuple[datetime, datetime]


def _subtract(start: datetime, end: datetime, covered: list[Interval]) -> list[Interval]:
    parts = [(start, end)]
    for c_start, c_end in sorted(covered):
        nxt: list[Interval] = []
        for s, e in parts:
            if c_end <= s or c_start >= e:
                nxt.append((s, e))
                continue
            if s < c_start:
                nxt.append((s, c_start))
            if c_end < e:
                nxt.append((c_end, e))
        parts = nxt
    return [(s, e) for s, e in parts if (e - s).total_seconds() >= 1]


def compute_windows(
    detections: list[tuple[datetime, str]],
    open_start: datetime,
    open_end: datetime,
    *,
    pre: int,
    post: int,
    merge_gap: int,
    max_seconds: int,
    covered: list[Interval] | None = None,
) -> list[ClipWindow]:
    """Thuật toán ở data-model.md §6.

    Bất biến: mỗi lần phát hiện trong `[open_start, open_end)` nằm trong ít nhất một clip (mới hoặc đã có),
    không clip nào dài quá `max_seconds`, và clip mới không chồng lên khoảng đã có clip `ok`.
    """
    times = sorted((t, a) for t, a in detections if open_start <= t < open_end)
    merged: list[ClipWindow] = []
    for t, alarm in times:
        w_start, w_end = t - timedelta(seconds=pre), t + timedelta(seconds=post)
        if merged and (w_start - merged[-1].end).total_seconds() < merge_gap:
            merged[-1].end = max(merged[-1].end, w_end)
            merged[-1].alarm_ids.append(alarm)
        else:
            merged.append(ClipWindow(w_start, w_end, [alarm]))
    lo, hi = open_start - timedelta(seconds=pre), open_end + timedelta(seconds=post)
    result: list[ClipWindow] = []
    for w in merged:
        start, end = max(w.start, lo), min(w.end, hi)
        for part_start, part_end in _subtract(start, end, covered or []):
            cursor = part_start
            while cursor < part_end:
                chunk_end = min(cursor + timedelta(seconds=max_seconds), part_end)
                ids = [a for t, a in times if cursor <= t <= chunk_end and a in w.alarm_ids]
                result.append(ClipWindow(cursor, chunk_end, ids))
                cursor = chunk_end
    return result


def clip_id(camera: str, start: datetime) -> str:
    return f"clip-{camera}-{start:%Y%m%d-%H%M%S}"


# ------------------------------------------------------------------ ghi clip


class ClipError(Exception):
    def __init__(self, message: str, playback_unavailable: bool = False) -> None:
        super().__init__(message)
        self.playback_unavailable = playback_unavailable


Runner = Callable[[list[str], float], "subprocess.CompletedProcess[str]"]


class ClipRecorder:
    """Lấy URL phát lại thẻ nhớ (hoặc cloud) và ghi bằng ffmpeg, rồi nén 720p/10 fps không tiếng (R7)."""

    def __init__(self, client: EzvizClient, config: Config, ffmpeg: str | None = None) -> None:
        self.client = client
        self.config = config
        self.ffmpeg = ffmpeg or shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
        self.ffprobe = shutil.which("ffprobe") or str(Path(self.ffmpeg).with_name("ffprobe"))
        self._procs: set[subprocess.Popen[str]] = set()
        self._lock = threading.Lock()
        self.stopping = threading.Event()

    def available(self) -> bool:
        return Path(self.ffmpeg).exists() or shutil.which(self.ffmpeg) is not None

    def stop(self) -> None:
        """Dừng mọi ffmpeg đang chạy (app thoát, Dừng giám sát): không để sót tiến trình."""
        self.stopping.set()
        with self._lock:
            procs = list(self._procs)
        for p in procs:
            if p.poll() is None:
                p.kill()

    def _run(self, args: list[str], timeout: float) -> tuple[int, str]:
        if self.stopping.is_set():
            raise ClipError("đang dừng")
        proc = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        with self._lock:
            self._procs.add(proc)
        try:
            _, err = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            _, err = proc.communicate()
            return -1, "quá thời gian"
        finally:
            with self._lock:
                self._procs.discard(proc)
        return proc.returncode, err or ""

    def duration(self, path: Path) -> float:
        try:
            out = subprocess.run(
                [self.ffprobe, "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
                capture_output=True, text=True, timeout=30, check=False,
            ).stdout.strip()
            return float(out or 0)
        except (OSError, ValueError, subprocess.TimeoutExpired):
            return 0.0

    def _urls(self, camera: Camera, window: ClipWindow) -> list[str]:
        start = window.start.strftime("%Y-%m-%d %H:%M:%S")
        stop = window.end.strftime("%Y-%m-%d %H:%M:%S")
        sources = [2]
        try:
            if self.client.device_status(camera.serial, camera.channel).cloud_status == 1:
                sources.append(3)
        except EzvizError:
            pass
        urls: list[str] = []
        errors: list[str] = []
        for source in sources:
            for protocol in (2, 4):  # HLS rồi FLV
                try:
                    urls.append(self.client.live_address(camera.serial, camera.channel, protocol, source, start, stop))
                except EzvizError as exc:
                    errors.append(f"{exc.code} {exc.message}")
        if not urls:
            raise ClipError(f"EZVIZ không cho phát lại: {'; '.join(errors) or 'không có URL'}", playback_unavailable=True)
        return urls

    def record(self, camera: Camera, window: ClipWindow, dest: Path) -> float:
        """Ghi clip vào `dest` (qua `.part` rồi `os.replace`). Trả về thời lượng thật (giây)."""
        seconds = max(1, round(window.seconds))
        cfg = self.config.clips
        workdir = Path(tempfile.mkdtemp(prefix="ezviz-clip-"))
        raw = workdir / "source.ts"
        try:
            last_error = ""
            for url in self._urls(camera, window):
                code, err = self._run(
                    [self.ffmpeg, "-hide_banner", "-loglevel", "error", "-y", "-rw_timeout", "15000000",
                     "-i", url, "-t", str(seconds), "-c", "copy", "-f", "mpegts", str(raw)],
                    timeout=seconds * FFMPEG_TIMEOUT_FACTOR + 60,
                )
                got = self.duration(raw) if raw.exists() else 0.0
                if got >= seconds * MIN_RECORDED_RATIO:
                    break
                last_error = redact(err.strip().splitlines()[-1]) if err.strip() else f"chỉ ghi được {got:.0f}s/{seconds}s"
                raw.unlink(missing_ok=True)
            else:
                raise ClipError(f"không ghi được video phát lại: {last_error}", playback_unavailable=True)
            part = dest.with_name(dest.name + ".part")
            code, err = self._run(
                [self.ffmpeg, "-hide_banner", "-loglevel", "error", "-y", "-i", str(raw),
                 "-vf", f"scale=-2:'min({cfg.height},ih)',fps={cfg.fps}", "-c:v", "libx264", "-preset", "veryfast",
                 "-crf", "28", "-pix_fmt", "yuv420p", "-an", "-movflags", "+faststart", "-f", "mp4", str(part)],
                timeout=seconds * FFMPEG_TIMEOUT_FACTOR + 120,
            )
            if code != 0 or not part.exists() or part.stat().st_size == 0:
                part.unlink(missing_ok=True)
                raise ClipError(f"nén clip lỗi: {redact(err.strip()[-200:]) or code}")
            got = self.duration(part)
            os.replace(part, dest)
            if cfg.keep_source:
                shutil.move(str(raw), str(dest.with_suffix(".source.ts")))
            return got or float(seconds)
        finally:
            shutil.rmtree(workdir, ignore_errors=True)


# ------------------------------------------------------------------ cắt clip một ngày


@dataclass
class DayResult:
    total: int = 0
    done: int = 0
    failed: int = 0
    skipped: int = 0
    fallback_reason: str | None = None
    person_events: int = 0


class ClipService:
    def __init__(
        self,
        config: Config,
        events: EventsLog,
        media: MediaStore,
        modes: Modes,
        clock: Clock,
        recorder: ClipRecorder,
    ) -> None:
        self.config = config
        self.events = events
        self.media = media
        self.modes = modes
        self.clock = clock
        self.recorder = recorder

    def person_detections(self, latest: dict[str, dict[str, Any]], camera: str, day: str) -> list[tuple[datetime, str]]:
        out = []
        for r in latest.values():
            if (r.get("type") == "event" and r.get("camera") == camera and r.get("date") == day
                    and r.get("window") == CUSTOMER_COUNT and self.modes.is_person(int(r.get("event_type") or 0))):
                rid = str(r["id"])
                out.append((parse_iso(r["timestamp"]), rid.removeprefix(ALARM_PREFIX)))
        return sorted(out)

    @staticmethod
    def ok_clips(latest: dict[str, dict[str, Any]], camera: str, day: str) -> list[dict[str, Any]]:
        return [r for r in latest.values() if r.get("type") == "video_clip" and r.get("camera") == camera
                and r.get("date") == day and r.get("clip_status") == "ok"]

    def plan(self, day: date, camera: Camera) -> tuple[list[ClipWindow], int]:
        latest = self.events.read_latest()
        day_s = date_str(day)
        start, end = self.modes.open_bounds(day, self.clock.tz)
        detections = self.person_detections(latest, camera.name, day_s)
        covered = [(parse_iso(r["clip_start"]), parse_iso(r["clip_end"])) for r in self.ok_clips(latest, camera.name, day_s)]
        c = self.config.clips
        windows = compute_windows(detections, start, end, pre=c.pre_seconds, post=c.post_seconds,
                                  merge_gap=c.merge_gap_seconds, max_seconds=c.max_seconds, covered=covered)
        return windows, len(detections)

    def process_day(self, day: date, camera: Camera, progress: Callable[[int, int], None] | None = None) -> DayResult:
        windows, persons = self.plan(day, camera)
        result = DayResult(total=len(windows), person_events=persons)
        if not windows:
            return result
        if not self.config.clips.enabled:
            result.fallback_reason = "clips_disabled"
            return result
        if not self.recorder.available():
            result.fallback_reason = "ffmpeg_missing"
            return result
        playback_errors = 0
        lock = threading.Lock()

        def one(w: ClipWindow) -> None:
            nonlocal playback_errors
            ok, unavailable = self._record_one(camera, w)
            with lock:
                if ok:
                    result.done += 1
                else:
                    result.failed += 1
                    playback_errors += int(unavailable)
                if progress:
                    progress(result.done, result.total)

        with ThreadPoolExecutor(max_workers=max(1, self.config.clips.max_concurrent)) as pool:
            list(pool.map(one, windows))
        if result.done == 0 and playback_errors == result.failed and result.failed:
            result.fallback_reason = "playback_unavailable"
        return result

    def _record_one(self, camera: Camera, w: ClipWindow) -> tuple[bool, bool]:
        rid = clip_id(camera.name, w.start)
        dest = self.media.reserve("clips", camera.name, w.start, "mp4")
        unavailable = False
        try:
            seconds = self.recorder.record(camera, w, dest)
            clip, status = self.media.relative(dest), "ok"
        except ClipError as exc:
            log.warning("Clip %s %s–%s lỗi: %s", camera.name, f"{w.start:%H:%M:%S}", f"{w.end:%H:%M:%S}", exc)
            clip, status, seconds, unavailable = None, "failed", w.seconds, exc.playback_unavailable
        finally:
            self.media.release(dest)
        record = build_record(
            id=rid, type="video_clip", camera=camera.name, device_serial=camera.serial, when=w.start,
            window=CUSTOMER_COUNT, abnormal=False, source="daily_job", camera_online=None,
            clip=clip, clip_start=iso(w.start), clip_end=iso(w.end),
            duration_s=round(max(seconds, 0.1), 1), alarm_ids=w.alarm_ids, clip_status=status,
        )
        self.events.append(record)
        if status == "ok":
            log.info("Clip %s %s (%.0fs, %d lượt người)", camera.name, clip, seconds, len(w.alarm_ids))
        return status == "ok", unavailable
