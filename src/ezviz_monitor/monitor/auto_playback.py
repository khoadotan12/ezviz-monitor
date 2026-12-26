"""Tự tải video thẻ nhớ theo khung 30 phút trong giờ mở cửa (005 §2, §5).

- Giờ mở cửa (mặc định 06:00–13:30) chia thành các khung 30 phút cố định 06:00–06:30 … 13:00–13:30 cho mỗi camera được chọn.
- Khung chỉ được tải khi đã kết thúc ít nhất 8 giây (`SETTLE`, giống giới hạn của playback.py), nên không bao giờ
  xin video tương lai hay sau giờ đóng cửa. Khung cuối chạy sau giờ đóng cửa + 8 giây.
- Mỗi lần tick (khởi động, Mac thức dậy, có mạng lại, hay theo chu kỳ) đối chiếu các khung đã qua của hôm nay với
  state DB; khung chưa có thì gom lại thành một lượt. Một lượt = một tin thông báo khi mọi camera xong.
- Tiến độ lưu theo (ngày, camera, khung). Khung đang tải dở khi thoát được tải tiếp lần sau, trong hạn giữ video.
  Một khung chỉ chạy một bản; khoảng thiếu sau lần đầu + 3 lần thử lại được ghi lại, không thử lại ở mỗi tick.
- Mac mất mạng hoặc ngủ giữa lúc tải không tính là một lần thử: khung quay về hàng đợi, giữ phần đã lưu, và tải tiếp
  khi có mạng lại (trong hạn giữ video).
- Ngày quán nghỉ (010): không xếp khung mới, dừng lượt đang tải và bỏ các khung còn chờ của ngày đó. Khung dở của ngày
  khác nằm chờ tới ngày mở cửa kế tiếp (trong hạn giữ video). Mở cửa lại trong ngày thì tải bù các khung đã qua.
- Tải trong luồng riêng (tối đa `WORKERS` khung cùng lúc, một khung mỗi camera); luồng chính chỉ đọc kết quả,
  nên scheduler, IPC và chụp ảnh không bao giờ phải chờ.
"""

from __future__ import annotations

import logging
import queue
import shutil
import threading
import time
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any, Callable, Protocol

from ezviz_monitor.clock import Clock, date_str, iso, parse_iso
from ezviz_monitor.config import Camera, Config
from ezviz_monitor.logging_setup import redact
from ezviz_monitor.monitor.closed_days import MAX_AHEAD_DAYS
from ezviz_monitor.monitor.media_retention import target_day
from ezviz_monitor.monitor.modes import never_closed
from ezviz_monitor.net import reachable
from ezviz_monitor.notify.dispatcher import Dispatcher, Notification
from ezviz_monitor.store.state import StateDB

log = logging.getLogger("ezviz_monitor.playback_auto")

WINDOW = timedelta(minutes=30)
SETTLE = timedelta(seconds=8)
TICK_SECONDS = 5
WORKERS = 2
MAX_DEFERRALS = 6
DEFER_DELAY = timedelta(minutes=10)
NETWORK_DELAY = timedelta(minutes=1)  # mất mạng: hỏi lại mỗi phút, không giới hạn số lần
NETWORK_REASON = "Mac mất mạng hoặc vừa ngủ, chờ có mạng lại"
SLEEP_GAP = 10.0  # giây: giờ thật chạy nhanh hơn đồng hồ monotonic chừng này nghĩa là Mac đã ngủ
KEEP_JOB_DAYS = 8
LIVE_LATENESS = timedelta(minutes=15)

PENDING, RUNNING, DONE, PARTIAL, FAILED, CANCELLED, EXPIRED = (
    "pending", "running", "done", "partial", "failed", "cancelled", "expired")
TERMINAL = {DONE, PARTIAL, FAILED, CANCELLED, EXPIRED}
# Lỗi tạm thời (mất mạng, camera bận/offline, ổ đầy): chưa tải được gì thì để lại sau, không tính là hết lượt.
TRANSIENT_HINTS = ("Mất kết nối", "Chờ luồng", "HTTP 5", "camera đang bận", "Không đủ chỗ trống", "mã 20007",
                   "Lỗi kết nối", "ConnectError", "ReadTimeout", "ConnectTimeout")


def hm(value: datetime) -> str:
    return value.strftime("%H:%M")


def clock_text(value: datetime) -> str:
    return value.strftime("%H:%M") if value.second == 0 else value.strftime("%H:%M:%S")


def day_windows(config: Config, day: date, tz: Any) -> list[tuple[datetime, datetime]]:
    """Các khung 30 phút cố định của một ngày, từ giờ mở cửa tới giờ đóng cửa."""
    start = datetime.combine(day, config.schedule.open_start, tzinfo=tz)
    end = datetime.combine(day, config.schedule.open_end, tzinfo=tz)
    out = []
    while start < end:
        stop = min(start + WINDOW, end)
        out.append((start, stop))
        start = stop
    return out


def merge(intervals: list[tuple[datetime, datetime]]) -> list[tuple[datetime, datetime]]:
    out: list[tuple[datetime, datetime]] = []
    for a, b in sorted(intervals):
        if out and a <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], b))
        else:
            out.append((a, b))
    return out


def ranges_text(intervals: list[tuple[datetime, datetime]], limit: int = 3) -> str:
    parts = [f"{clock_text(a)}–{clock_text(b)}" for a, b in merge(intervals)]
    return ", ".join(parts[:limit]) + ("…" if len(parts) > limit else "")


def _intervals(job: dict[str, Any]) -> list[tuple[datetime, datetime]]:
    return [(parse_iso(a), parse_iso(b)) for a, b in job.get("missing") or []]


def is_transient(reason: str) -> bool:
    return any(hint in reason for hint in TRANSIENT_HINTS)


# ---------------------------------------------------------------- tải một khung


class JobContext:
    """Cầu nối luồng tải ↔ điều phối: dừng, báo tiến độ, đăng ký hàm huỷ luồng mạng."""

    def __init__(self, on_progress: Callable[[float, str], None]) -> None:
        self.stop = threading.Event()
        self.network_lost = False  # Mac mất mạng/ngủ trong lúc tải: phần thiếu không tính là một lần thử
        self._aborts: list[Callable[[], None]] = []
        self._on_progress = on_progress

    def register(self, abort: Callable[[], None]) -> None:
        self._aborts.append(abort)
        if self.stop.is_set():
            abort()

    def cancel(self) -> None:
        self.stop.set()
        for abort in list(self._aborts):
            try:
                abort()
            except Exception:  # pragma: no cover - huỷ luồng mạng không được làm hỏng việc dừng
                pass

    def progress(self, fraction: float, message: str = "") -> None:
        self._on_progress(max(0.0, min(1.0, fraction)), message)


class Runner(Protocol):
    def __call__(self, camera: Camera, start: datetime, end: datetime, folder: Path,
                 ctx: JobContext) -> list[dict[str, Any]]: ...


class SdRunner:
    """Tải thật: dùng lại đúng đường ống tải tay của playback.py (5 phút/đoạn, 4×→2×→1×, ffmpeg kiểm tra)."""

    def __init__(self, client: Any, min_free_gb: float) -> None:
        self.client = client
        self.min_free_gb = min_free_gb

    def __call__(self, camera: Camera, start: datetime, end: datetime, folder: Path,
                 ctx: JobContext) -> list[dict[str, Any]]:
        from ezviz_monitor import playback

        if not self._online():  # không có mạng thì khỏi mở luồng, khỏi dùng hết lượt thử lại
            ctx.network_lost = True
            raise playback.PlaybackError(NETWORK_REASON)
        session = playback.PlaybackSession(self.client, playback.MAX_STREAMS)
        ctx.register(session.abort)
        if ctx.stop.is_set():
            raise InterruptedError

        def notify(_phase: str, message: str, fraction: float) -> None:
            ctx.progress(fraction, message)

        # time.monotonic() đứng yên khi Mac ngủ, time.time() thì không.
        wall, mono = time.time(), time.monotonic()
        outcomes = playback.run_window(session, camera, start, end, folder, self.min_free_gb, notify)
        if any(o["missing"] for o in outcomes):
            slept = (time.time() - wall) - (time.monotonic() - mono) > SLEEP_GAP
            ctx.network_lost = session.offline or slept or not self._online()
        return outcomes

    def _online(self) -> bool:
        return reachable(self.client.http, self.client.secrets.ezviz_api_base)


class InlineExecutor:
    """Chạy ngay trong luồng gọi (cho test): kết quả có ở lần tick sau."""

    def submit(self, fn: Callable[..., Any], *args: Any, **kwargs: Any) -> Future:
        future: Future = Future()
        try:
            future.set_result(fn(*args, **kwargs))
        except BaseException as exc:  # noqa: BLE001 - giống ThreadPoolExecutor
            future.set_exception(exc)
        return future

    def shutdown(self, wait: bool = True, cancel_futures: bool = False) -> None:
        pass


@dataclass
class Inflight:
    camera: str
    date: str
    window: str
    window_end: str
    ctx: JobContext
    future: Future | None = None
    fraction: float = 0.0
    message: str = ""
    started_at: str = ""


@dataclass
class _Result:
    key: tuple[str, str, str]
    kind: str  # ok | cancelled | error
    outcomes: list[dict[str, Any]] = field(default_factory=list)
    error: str = ""
    network_lost: bool = False


# ---------------------------------------------------------------- điều phối


class AutoPlayback:
    def __init__(self, config: Config, state: StateDB, clock: Clock, dispatcher: Dispatcher, runner: Runner,
                 executor: Any = None, disk_free: Callable[[Path], float] | None = None,
                 is_closed: Callable[[date], bool] = never_closed) -> None:
        self.config = config
        self.state = state
        self.clock = clock
        self.dispatcher = dispatcher
        self.runner = runner
        self.executor = executor or ThreadPoolExecutor(max_workers=WORKERS, thread_name_prefix="auto-playback")
        self.disk_free = disk_free or _free_gb
        self.is_closed = is_closed
        self.lock = threading.Lock()
        self.inflight: dict[tuple[str, str, str], Inflight] = {}
        self.results: queue.Queue[_Result] = queue.Queue()
        self.stopping = False
        self.saved_at: dict[str, str] = {}
        self.on_saved: Callable[[str, str], None] | None = None  # (camera, date) sau khi có file mới

    # ------------------------------------------------------------ vòng đời

    def start(self) -> None:
        """Lúc bắt đầu giám sát: khung đang tải dở của lần trước quay về hàng đợi."""
        resumed = self.state.playback_reset_running()
        if resumed:
            log.info("Tiếp tục %d khung video thẻ nhớ đang tải dở lần trước", resumed)
        self.state.playback_purge(date_str(self.clock.now() - timedelta(days=KEEP_JOB_DAYS)))

    def stop(self, timeout: float = 15.0) -> None:
        """Dừng/Thoát: huỷ mọi luồng tải, giữ file đã xong, đưa khung dở về hàng đợi. Không gửi tin."""
        self.stopping = True
        with self.lock:
            running = list(self.inflight.values())
        for job in running:
            job.ctx.cancel()
        try:
            self.executor.shutdown(wait=False, cancel_futures=True)
        except TypeError:  # pragma: no cover
            self.executor.shutdown(wait=False)
        deadline = self.clock_monotonic() + timeout
        for job in running:
            if job.future is not None:
                try:
                    job.future.result(timeout=max(0.1, deadline - self.clock_monotonic()))
                except Exception:
                    pass
        self.state.playback_reset_running()
        with self.lock:
            self.inflight.clear()

    @staticmethod
    def clock_monotonic() -> float:
        return time.monotonic()

    def on_wake(self) -> None:
        """Mac thức dậy / có mạng lại: thử ngay các khung đang chờ vì lỗi tạm thời."""
        for job in self.state.playback_jobs(status=PENDING):
            if job["next_attempt_at"]:
                self.state.playback_update(job["date"], job["camera"], job["window_start"], next_attempt_at=None)

    def busy_folders(self) -> set[Path]:
        with self.lock:
            return {self.folder(j.camera, j.date) for j in self.inflight.values()}

    def downloading(self, day: str) -> bool:
        with self.lock:
            return any(j.date == day for j in self.inflight.values())

    def folder(self, camera: str, day: str) -> Path:
        return self.config.data_dir / "playback" / camera / day

    # ------------------------------------------------------------ tick

    def tick(self) -> None:
        if self.stopping:
            return
        now = self.clock.now()
        self._drain(now)
        self._expire(now)
        if self.is_closed(now.date()):
            self._pause_closed(now)
        else:
            self._reconcile(now)
            self._dispatch(now)
        self._drain(now)
        self._close_batches(now)

    def _expire(self, now: datetime) -> None:
        """Khung chờ của ngày N-4 trở về trước: không tải nữa (video ngày đó đã tới lượt dọn)."""
        last = target_day(now.date(), self.config.media_retention_days)
        for job in self.state.playback_jobs(status=PENDING):
            if date.fromisoformat(job["date"]) <= last:
                self.state.playback_update(job["date"], job["camera"], job["window_start"], status=EXPIRED,
                                           finished_at=iso(now), message="quá hạn giữ video, không tải nữa")

    def _pause_closed(self, now: datetime) -> None:
        """Hôm nay quán nghỉ: dừng mọi lượt tự tải (giữ phần đã lưu), bỏ khung còn chờ của hôm nay."""
        with self.lock:
            running = [j for j in self.inflight.values() if not j.ctx.stop.is_set()]
        for job in running:
            job.ctx.cancel()
        if running:
            log.info("Hôm nay quán nghỉ: dừng tự tải video thẻ nhớ")
        self.state.playback_drop_pending(date_str(now))

    def _reconcile(self, now: datetime) -> None:
        cams = self.config.auto_playback_cameras
        if not cams:
            return
        day = now.date()
        day_s = date_str(day)
        known = {(j["camera"], j["window_start"]) for j in self.state.playback_jobs(date=day_s)}
        ready = [(a, b) for a, b in day_windows(self.config, day, self.clock.tz) if b + SETTLE <= now]
        new = [(cam.name, hm(a), hm(b)) for a, b in ready for cam in cams if (cam.name, hm(a)) not in known]
        if not new:
            return
        starts = sorted({s for _, s, _ in new})
        ends = sorted({e for _, _, e in new})
        last_end = datetime.combine(day, datetime.strptime(ends[-1], "%H:%M").time(), tzinfo=self.clock.tz)
        kind = "live" if len(starts) == 1 and now - last_end <= LIVE_LATENESS else "catchup"
        batch = f"{day_s}_{starts[0].replace(':', '')}-{ends[-1].replace(':', '')}_{now:%H%M%S}"
        added = self.state.playback_add_batch(batch, day_s, kind, iso(now), new)
        if added:
            if kind == "catchup":
                log.info("Tải bù video thẻ nhớ %s–%s: %d khung", starts[0], ends[-1], added)
            else:
                log.info("Bắt đầu tải video thẻ nhớ %s–%s", starts[0], ends[-1])

    def _dispatch(self, now: datetime) -> None:
        selected = {c.name: c for c in self.config.auto_playback_cameras}
        for job in self.state.playback_jobs(status=PENDING):
            with self.lock:
                if len(self.inflight) >= WORKERS:
                    return
                busy_cams = {j.camera for j in self.inflight.values()}
            key = (job["date"], job["camera"], job["window_start"])
            if job["camera"] in busy_cams or key in self.inflight:
                continue
            if job["next_attempt_at"] and parse_iso(job["next_attempt_at"]) > now:
                continue
            cam = selected.get(job["camera"])
            if cam is None:
                self.state.playback_update(*key, status=CANCELLED, finished_at=iso(now),
                                           message="camera đã tắt tự tải video")
                continue
            hold = self._precheck(cam)
            if hold:
                self._defer(job, now, hold)
                continue
            self._submit(job, cam, now)

    def _precheck(self, cam: Camera) -> str:
        if self.state.get_camera_state(cam.serial).get("online") == 0:
            return "camera đang offline"
        free = self.disk_free(self.config.data_dir)
        if free < self.config.disk.min_free_gb + 1:
            return f"ổ đĩa chỉ còn {free:.1f} GB, chưa đủ chỗ để tải video"
        return ""

    def _defer(self, job: dict[str, Any], now: datetime, reason: str) -> None:
        key = (job["date"], job["camera"], job["window_start"])
        deferrals = int(job["deferrals"]) + 1
        if deferrals > MAX_DEFERRALS:
            whole = self._window(job)
            self.state.playback_update(*key, status=FAILED, finished_at=iso(now), message=reason,
                                       missing=[[iso(whole[0]), iso(whole[1])]],
                                       segments_total=-(-int((whole[1] - whole[0]).total_seconds()) // 300),
                                       segments_ok=0, deferrals=deferrals)
            log.warning("%s · %s–%s: không tải được video (%s)", job["camera"], job["window_start"],
                        job["window_end"], reason)
            return
        if job["message"] != reason:
            log.info("%s · %s–%s: tạm hoãn tải video (%s), thử lại sau %d phút", job["camera"],
                     job["window_start"], job["window_end"], reason, DEFER_DELAY.seconds // 60)
        self.state.playback_update(*key, deferrals=deferrals, next_attempt_at=iso(now + DEFER_DELAY),
                                   message=reason)

    def _wait_network(self, job: dict[str, Any], now: datetime, new: int = 0) -> None:
        """Mac mất mạng: đưa khung về hàng đợi mà không tính lần hoãn; phần đã lưu được giữ và cộng dồn."""
        if job["message"] != NETWORK_REASON:
            log.info("%s · %s–%s: %s rồi tải tiếp (không tính lần thử)", job["camera"], job["window_start"],
                     job["window_end"], NETWORK_REASON)
        self.state.playback_update(job["date"], job["camera"], job["window_start"], status=PENDING,
                                   next_attempt_at=iso(now + NETWORK_DELAY), message=NETWORK_REASON,
                                   new_files=int(job["new_files"] or 0) + new)

    def _window(self, job: dict[str, Any]) -> tuple[datetime, datetime]:
        day = date.fromisoformat(job["date"])
        a = datetime.combine(day, datetime.strptime(job["window_start"], "%H:%M").time(), tzinfo=self.clock.tz)
        b = datetime.combine(day, datetime.strptime(job["window_end"], "%H:%M").time(), tzinfo=self.clock.tz)
        return a, b

    def _submit(self, job: dict[str, Any], cam: Camera, now: datetime) -> None:
        key = (job["date"], job["camera"], job["window_start"])
        start, end = self._window(job)
        # Không bao giờ xin video tương lai hay sau giờ đóng cửa.
        _, close = day_windows(self.config, start.date(), self.clock.tz)[-1]
        end = min(end, close, now - SETTLE)
        if end <= start:
            return
        folder = self.folder(cam.name, job["date"])

        def on_progress(fraction: float, message: str) -> None:
            with self.lock:
                item = self.inflight.get(key)
                if item:
                    item.fraction, item.message = fraction, redact(message)

        ctx = JobContext(on_progress)
        item = Inflight(cam.name, job["date"], job["window_start"], job["window_end"], ctx, started_at=iso(now))
        with self.lock:
            self.inflight[key] = item
        self.state.playback_update(*key, status=RUNNING, attempts=int(job["attempts"]) + 1, next_attempt_at=None)

        def work() -> None:
            try:
                outcomes = self.runner(cam, start, end, folder, ctx)
            except InterruptedError:
                self.results.put(_Result(key, "cancelled"))
            except Exception as exc:  # thông điệp có thể chứa URL có chữ ký: chỉ giữ phần đã che
                text = str(exc) if exc.__class__.__name__ in ("PlaybackError", "MissingVideo") \
                    else f"{type(exc).__name__}: {redact(str(exc))[:160]}"
                self.results.put(_Result(key, "error", error=text, network_lost=ctx.network_lost))
            else:
                self.results.put(_Result(key, "cancelled" if ctx.stop.is_set() else "ok", outcomes,
                                         network_lost=ctx.network_lost))

        try:
            item.future = self.executor.submit(work)
        except RuntimeError:  # executor đã tắt (đang dừng)
            with self.lock:
                self.inflight.pop(key, None)
            self.state.playback_update(*key, status=PENDING)

    def _drain(self, now: datetime) -> None:
        while True:
            try:
                result = self.results.get_nowait()
            except queue.Empty:
                return
            with self.lock:
                self.inflight.pop(result.key, None)
            job = self.state.playback_job(*result.key)
            if job is None:
                continue
            if result.kind == "cancelled" or self.stopping:
                self.state.playback_update(*result.key, status=PENDING)
                continue
            if result.kind == "error":
                if result.network_lost:
                    self._wait_network(job, now)
                else:
                    self._finish_error(job, now, result.error)
            else:
                self._finish(job, now, result.outcomes, result.network_lost)

    def _finish_error(self, job: dict[str, Any], now: datetime, error: str) -> None:
        if is_transient(error):
            self.state.playback_update(job["date"], job["camera"], job["window_start"], status=PENDING)
            self._defer(self.state.playback_job(job["date"], job["camera"], job["window_start"]) or job, now, error)
            return
        a, b = self._window(job)
        self.state.playback_update(job["date"], job["camera"], job["window_start"], status=FAILED,
                                   finished_at=iso(now), message=error, missing=[[iso(a), iso(b)]],
                                   segments_total=max(1, int((b - a) / timedelta(minutes=5))), segments_ok=0)
        log.warning("%s · %s–%s: không tải được video — %s", job["camera"], job["window_start"], job["window_end"],
                    error)

    def _finish(self, job: dict[str, Any], now: datetime, outcomes: list[dict[str, Any]],
                network_lost: bool = False) -> None:
        key = (job["date"], job["camera"], job["window_start"])
        total = len(outcomes)
        ok = sum(1 for o in outcomes if o["ok"])
        new = sum(1 for o in outcomes if o["new"])
        missing = merge([iv for o in outcomes for iv in o["missing"]])
        reasons = [o["reason"] for o in outcomes if o["reason"]]
        reason = reasons[0] if reasons else ""
        nothing = ok == 0 and new == 0
        if missing and network_lost:
            self._wait_network(job, now, new)
            self._note_saved(job, now, new)
            return
        if missing and nothing and is_transient(reason) and int(job["deferrals"]) < MAX_DEFERRALS:
            self.state.playback_update(*key, status=PENDING)
            self._defer(job, now, reason)
            return
        status = DONE if not missing else (FAILED if nothing else PARTIAL)
        self.state.playback_update(*key, status=status, finished_at=iso(now), segments_total=total,
                                   segments_ok=ok, new_files=int(job["new_files"] or 0) + new, message=reason or None,
                                   missing=[[iso(a), iso(b)] for a, b in missing])
        window = f"{job['window_start']}–{job['window_end']}"
        if status == DONE:
            log.info("%s · %s: đủ %d/%d đoạn video%s", job["camera"], window, ok, total,
                     f", lưu mới {new} file" if new else " (đã có sẵn)")
        else:
            log.warning("%s · %s: còn thiếu %s (%d/%d đoạn) — %s", job["camera"], window, ranges_text(missing, 8),
                        ok, total, reason or "không rõ lý do")
        self._note_saved(job, now, new)

    def _note_saved(self, job: dict[str, Any], now: datetime, new: int) -> None:
        if new:
            self.saved_at[job["camera"]] = iso(now)
            if self.on_saved:
                self.on_saved(job["camera"], job["date"])

    # ------------------------------------------------------------ thông báo theo lượt

    def _close_batches(self, now: datetime) -> None:
        for batch in self.state.playback_open_batches():
            jobs = self.state.playback_jobs(batch_id=batch["id"])
            if any(j["status"] not in TERMINAL for j in jobs):
                continue
            note = batch_notification(self.config, jobs, batch["kind"])
            if self.state.playback_close_batch(batch["id"], "notified" if note else "silent", iso(now)) and note:
                self.dispatcher.send(note)

    # ------------------------------------------------------------ trạng thái cho app

    def live(self) -> dict[str, dict[str, Any]]:
        with self.lock:
            return {j.camera: {"date": j.date, "window": f"{j.window}–{j.window_end}", "progress": round(j.fraction, 3),
                               "message": j.message, "started_at": j.started_at}
                    for j in self.inflight.values()}


def batch_notification(config: Config, jobs: list[dict[str, Any]], kind: str) -> Notification | None:
    """Một tin cho cả lượt (mọi camera). None nếu lượt không lưu thêm gì và không thiếu gì, hoặc bị huỷ."""
    done = [j for j in jobs if j["status"] in (DONE, PARTIAL, FAILED)]
    if not done:
        return None
    new = sum(int(j["new_files"] or 0) for j in done)
    missing_any = any(j["missing"] for j in done)
    if not new and not missing_any:
        return None
    span = f"{min(j['window_start'] for j in done)}–{max(j['window_end'] for j in done)}"
    order = [c.name for c in config.cameras]
    cams = sorted({j["camera"] for j in done}, key=lambda n: order.index(n) if n in order else 99)
    per: list[tuple[str, int, int, list[tuple[datetime, datetime]]]] = []
    for cam in cams:
        rows = [j for j in done if j["camera"] == cam]
        per.append((cam, sum(int(j["segments_ok"] or 0) for j in rows), sum(int(j["segments_total"] or 0) for j in rows),
                    merge([iv for j in rows for iv in _intervals(j)])))
    saved = f"Lưu mới {new} file vào data/playback." if new else "Không có file mới."
    if kind == "catchup":
        saved += " Đã tải bù các khung bị lỡ khi Mac tắt hoặc app chưa chạy."
    if not missing_any:
        title = f"Đã tải xong video {span} · " + " · ".join(f"{cam} {ok}/{total}" for cam, ok, total, _ in per)
        return Notification(title=title, body=saved)
    parts = [f"{cam} đủ" if not gaps else f"{cam} thiếu {ranges_text(gaps)}" for cam, _, _, gaps in per]
    if not new and all(int(j["segments_ok"] or 0) == 0 for j in done):
        title = f"Không tải được video {span} · " + " · ".join(parts)
    else:
        title = f"Video {span} còn thiếu · " + " · ".join(parts)
    reason = next((j["message"] for j in done if j["missing"] and j["message"]), "")
    body = saved + (f" Lý do: {reason}." if reason else "") + " Chi tiết trong Hoạt động; có thể tải lại tay ở mục Video thẻ nhớ."
    return Notification(title=title, body=body)


def next_run_at(config: Config, now: datetime, tz: Any,
                is_closed: Callable[[date], bool] = never_closed) -> datetime | None:
    """Lần tự tải kế tiếp: cuối khung sắp kết thúc + 8 giây (hôm nay, hoặc khung đầu của ngày mở cửa kế tiếp)."""
    if not config.auto_playback_cameras:
        return None
    for ahead in range(MAX_AHEAD_DAYS + 2):
        day = now.date() + timedelta(days=ahead)
        if is_closed(day):
            continue
        for _, end in day_windows(config, day, tz):
            if end + SETTLE > now:
                return end + SETTLE
    return None


def playback_status(config: Config, state: StateDB | None, clock: Clock,
                    coordinator: AutoPlayback | None = None,
                    is_closed: Callable[[date], bool] = never_closed) -> dict[str, dict[str, Any]]:
    """Trạng thái tự tải từng camera cho dashboard (cả khi giám sát đang dừng: chỉ đọc state DB)."""
    now = clock.now()
    today = date_str(now)
    live = coordinator.live() if coordinator else {}
    selected = {c.name for c in config.auto_playback_cameras}
    nxt = next_run_at(config, now, clock.tz, is_closed)
    out: dict[str, dict[str, Any]] = {}
    for cam in config.cameras:
        jobs = state.playback_jobs(camera=cam.name, since_date=date_str(now - timedelta(days=3))) if state else []
        finished = [j for j in jobs if j["status"] in (DONE, PARTIAL, FAILED) and j["finished_at"]]
        last = max(finished, key=lambda j: (j["finished_at"], j["date"], j["window_start"])) if finished else None
        today_jobs = [j for j in jobs if j["date"] == today]
        gaps = merge([iv for j in today_jobs if j["status"] in (PARTIAL, FAILED) for iv in _intervals(j)])
        queued = [j for j in jobs if j["status"] in (PENDING, RUNNING)]
        waiting = next((j for j in queued if j["next_attempt_at"] and j["message"]), None)
        out[cam.name] = {
            "enabled": cam.name in selected,
            "next_run_at": iso(nxt) if nxt and cam.name in selected else None,
            "current": live.get(cam.name),
            "queued": len(queued),
            "waiting_reason": waiting["message"] if waiting else None,
            "today_done": sum(1 for j in today_jobs if j["status"] == DONE),
            "today_windows": len(day_windows(config, now.date(), clock.tz)),
            "gaps_today": [f"{clock_text(a)}–{clock_text(b)}" for a, b in gaps],
            "last": None if not last else {
                "date": last["date"],
                "window": f"{last['window_start']}–{last['window_end']}",
                "status": last["status"],
                "finished_at": last["finished_at"],
                "segments_ok": last["segments_ok"],
                "segments_total": last["segments_total"],
                "new_files": last["new_files"],
                "missing": [f"{clock_text(a)}–{clock_text(b)}" for a, b in merge(_intervals(last))],
                "message": last["message"],
            },
            "saved_at": coordinator.saved_at.get(cam.name) if coordinator else None,
        }
    return out


def _free_gb(path: Path) -> float:
    while not path.exists() and path != path.parent:
        path = path.parent
    try:
        return shutil.disk_usage(path).free / 1024**3
    except OSError:
        return 0.0
