"""`ezviz-monitor serve` (002 FR-104, FR-116): chạy giám sát như tiến trình con của app macOS.

stdout chỉ chứa JSON Lines (xem specs/002-macos-app/contracts/ipc.md); log chữ đi ra stderr và file log.
EOF trên stdin, mất tiến trình cha, SIGTERM hoặc lệnh `shutdown` → dừng êm, gửi `stopped`, thoát mã 0.
"""

from __future__ import annotations

import json
import logging
import os
import queue
import signal
import sys
import threading
from datetime import datetime
from pathlib import Path
from typing import IO, Any, Callable

import httpx

from ezviz_monitor import __version__
from ezviz_monitor.clock import Clock, SystemClock, iso
from ezviz_monitor.config import ConfigError, log_dir
from ezviz_monitor.lock import LockHeld, ProcessLock, read_pid
from ezviz_monitor.logging_setup import redact, setup_logging

log = logging.getLogger("ezviz_monitor.serve")

EXIT_OK, EXIT_ERROR, EXIT_CONFIG, EXIT_LOCKED = 0, 1, 2, 4
STATE_EVERY_SECONDS = 5.0

CATEGORIES = (
    ("ezviz_monitor.snapshot", "snapshot"),
    ("ezviz_monitor.playback", "playback"),
    ("ezviz_monitor.closed_days", "lifecycle"),
    ("ezviz_monitor.retention", "storage"),
    ("ezviz_monitor.monitor.health", "camera"),
    ("ezviz_monitor.monitor.alarms", "alarm"),
    ("ezviz_monitor.ezviz", "api"),
    ("ezviz_monitor.notify", "notify"),
    ("ezviz_monitor.serve", "lifecycle"),
)


def category_for(logger_name: str) -> str:
    for prefix, category in CATEGORIES:
        if logger_name.startswith(prefix):
            return category
    return "system"


class JsonOut:
    """Ghi JSON Lines an toàn giữa các luồng; mất app (ống bị đóng) thì im lặng."""

    def __init__(self, stream: IO[str]) -> None:
        self.stream = stream
        self.lock = threading.Lock()
        self.broken = False

    def send(self, message: dict[str, Any]) -> None:
        line = json.dumps(message, ensure_ascii=False, default=str)
        with self.lock:
            if self.broken:
                return
            try:
                self.stream.write(line + "\n")
                self.stream.flush()
            except (BrokenPipeError, ValueError, OSError):
                self.broken = True


class ActivityHandler(logging.Handler):
    """Chuyển log INFO trở lên thành message `activity` (đã che secret)."""

    def __init__(self, out: JsonOut, clock: Clock) -> None:
        super().__init__(logging.INFO)
        self.out = out
        self.clock = clock

    def emit(self, record: logging.LogRecord) -> None:
        try:
            message = redact(record.getMessage())
        except Exception:  # pragma: no cover - log hỏng không được làm sập backend
            return
        level = "error" if record.levelno >= logging.ERROR else "warning" if record.levelno >= logging.WARNING else "info"
        self.out.send({"type": "activity", "ts": iso(self.clock.now()), "level": level,
                       "category": category_for(record.name), "message": message})


def _reader(stream: IO[str], commands: queue.Queue[dict[str, Any]]) -> None:
    for line in stream:
        line = line.strip()
        if not line:
            continue
        try:
            cmd = json.loads(line)
        except json.JSONDecodeError:
            commands.put({"cmd": "__invalid__", "raw": line[:200]})
            continue
        if isinstance(cmd, dict):
            commands.put(cmd)
    commands.put({"cmd": "__eof__"})


class Server:
    def __init__(self, project: Path, out: JsonOut, clock: Clock, http: httpx.Client | None = None,
                 mac_runner: Callable[..., object] | None = None) -> None:
        self.project = project
        self.out = out
        self.clock = clock
        self.http = http
        self.mac_runner = mac_runner
        self.stop = threading.Event()
        self.app: Any = None
        self.started_at: datetime | None = None
        self.app_overrides: dict[str, Any] = {}  # test: thay bộ tải video thẻ nhớ

    # ------------------------------------------------------------ lệnh

    def state(self) -> dict[str, Any]:
        from ezviz_monitor.status_info import build_state

        return build_state(self.app.config, self.clock, self.app.state, self.app.snapshots, self.started_at,
                           playback=self.app.auto_playback, cleanup=self.app.cleaner.prompt)

    def send_state(self) -> None:
        try:
            self.out.send(self.state())
        except Exception:
            log.exception("Không dựng được trạng thái cho app")

    def handle(self, cmd: dict[str, Any]) -> None:
        from ezviz_monitor.monitor.daily import write_readme
        from ezviz_monitor.monitor.snapshots import SnapshotError

        name = cmd.get("cmd")
        cid = cmd.get("id")

        def reply(ok: bool, data: Any = None, error: str | None = None) -> None:
            if cid is not None:
                msg: dict[str, Any] = {"type": "result", "id": cid, "ok": ok}
                msg["data" if ok else "error"] = data if ok else error
                self.out.send(msg)

        if name in ("__eof__", "shutdown"):
            log.info("Nhận lệnh dừng từ app" if name == "shutdown" else "App đã đóng kết nối; dừng giám sát")
            self.stop.set()
            reply(True)
        elif name == "refresh":
            self.send_state()
            reply(True)
        elif name == "capture_now":
            camera_name = str(cmd.get("camera", ""))
            try:
                camera = self.app.config.camera(camera_name)
            except ConfigError as exc:
                reply(False, error=str(exc))
                return
            try:
                record = self.app.snapshots.capture(camera, source="manual")
            except SnapshotError as exc:
                log.warning("%s: chụp ngay không được — %s", camera.name, exc)
                reply(False, error=str(exc))
            except Exception as exc:  # lỗi EZVIZ (xác thực, giới hạn) — báo lại cho app
                log.warning("%s: chụp ngay không được — %s", camera.name, exc)
                reply(False, error=redact(str(exc)))
            else:
                reply(True, {"image": record["image"], "timestamp": record["timestamp"]})
            self.send_state()
        elif name == "cleanup":
            try:
                data = self.app.cleaner.answer(str(cmd.get("prompt", "")), cmd.get("confirm") is True)
            except Exception as exc:
                log.warning("Không dọn được dữ liệu cũ: %s", exc)
                reply(False, error=redact(str(exc)))
            else:
                reply(True, data)
            self.send_state()
        elif name == "closed_days":
            try:
                changed = self.app.closed.change(cmd.get("days"), cmd.get("closed"))
                if changed:
                    self.app.daily.closed_changed(changed)
                    write_readme(self.app.config, self.clock.tz, self.app.closed.for_readme())
            except Exception as exc:
                log.warning("Không đổi được ngày nghỉ: %s", exc)
                reply(False, error=redact(str(exc)))
            else:
                reply(True, {"changed": changed})
            self.send_state()
        elif name == "__invalid__":
            log.warning("Bỏ qua lệnh không phải JSON từ app")
        else:
            reply(False, error=f"lệnh không hỗ trợ: {name}")

    def _playback_saved(self, camera: str, day: str) -> None:
        """Có file video mới: báo app làm mới danh sách Video thẻ nhớ."""
        self.out.send({"type": "playback_saved", "camera": camera, "date": day})

    # ------------------------------------------------------------ vòng đời

    def run(self, stdin: IO[str], tick_seconds: float = 1.0, lock_file: Path | None = None) -> int:
        from ezviz_monitor.app import build_app, open_state, register_jobs
        from ezviz_monitor.migrations import migrate_workspace
        from ezviz_monitor.monitor.daily import write_readme
        from ezviz_monitor.monitor.scheduler import write_heartbeat
        from ezviz_monitor.notify.dispatcher import purge_legacy_detection
        from ezviz_monitor.settings_io import SettingsError

        lock_file = lock_file or _lock_path()
        try:
            lock = ProcessLock(lock_file)
            lock.acquire()
        except LockHeld:
            pid = read_pid(lock_file)
            self.out.send({"type": "fatal", "code": "locked", "pid": pid,
                           "message": f"Đã có một tiến trình giám sát khác đang chạy (pid {pid}). "
                                      "Có thể là LaunchAgent cũ: dùng Chuyển đổi trong app."})
            return EXIT_LOCKED
        try:
            try:
                # Workspace cũ: giờ mở cửa 06–13, H3C 5 phút. Chạy một lần, giữ sửa đổi sau đó của người dùng.
                migration_state = open_state(self.clock)
                try:
                    migrated = migrate_workspace(self.project, migration_state, self.clock)
                except (SettingsError, OSError, ValueError) as exc:
                    migrated = [f"lỗi: {exc}"]
                finally:
                    migration_state.close()
                self.app = build_app(self.project, clock=self.clock, http=self.http, mac_runner=self.mac_runner,
                                     **self.app_overrides)
            except ConfigError as exc:
                self.out.send({"type": "fatal", "code": "config", "message": str(exc)})
                return EXIT_CONFIG
            ppid = os.getppid()
            self.started_at = self.clock.now()
            self.out.send({"type": "hello", "version": __version__, "pid": os.getpid(),
                           "project": str(self.project)})
            log.info("Bắt đầu giám sát %d camera", len(self.app.config.enabled_cameras))
            if migrated:
                log.info("Cập nhật config.toml cho bản mới: %s", "; ".join(migrated))
            write_heartbeat(self.app.config.data_dir, self.clock.now())
            write_readme(self.app.config, self.clock.tz, self.app.closed.for_readme())
            purge_legacy_detection(self.app.state)
            self.app.auto_playback.on_saved = self._playback_saved
            register_jobs(self.app)
            self.send_state()
            commands: queue.Queue[dict[str, Any]] = queue.Queue()
            threading.Thread(target=_reader, args=(stdin, commands), daemon=True, name="stdin").start()
            try:
                self.app.alarms.catchup()
            except Exception as exc:
                log.warning("Bắt kịp sự kiện lỗi: %s; sẽ thử lại ở chu kỳ sau", redact(str(exc)))
            last_state = 0.0
            while not self.stop.is_set():
                try:
                    cmd = commands.get(timeout=tick_seconds)
                except queue.Empty:
                    cmd = None
                if cmd is not None:
                    self.handle(cmd)
                    continue
                self.app.scheduler.tick()
                if os.getppid() != ppid:
                    log.info("App đã thoát; dừng giám sát")
                    break
                now = _monotonic()
                if now - last_state >= STATE_EVERY_SECONDS:
                    self.send_state()
                    last_state = now
            log.info("Đã dừng giám sát")
            return EXIT_OK
        finally:
            if self.app is not None:
                try:
                    self.app.daily.stop()  # dừng ffmpeg của job buổi sáng: không để sót tiến trình
                except Exception:
                    pass
                try:
                    self.app.auto_playback.stop()  # huỷ luồng tải video, giữ file đã xong, không gửi tin
                except Exception:
                    log.exception("Dừng tải video thẻ nhớ lỗi")
                try:
                    self.app.state.close()
                except Exception:
                    pass
            lock.release()
            self.out.send({"type": "stopped"})


def _monotonic() -> float:
    import time

    return time.monotonic()


def _lock_path() -> Path:
    from ezviz_monitor.config import state_dir

    return state_dir() / "run.lock"


def main(project: Path) -> int:
    out = JsonOut(sys.stdout)
    # Mọi thứ in nhầm ra stdout (print) sẽ phá giao thức: chuyển sang stderr.
    sys.stdout = sys.stderr
    clock = SystemClock()
    setup_logging(log_dir(), console=True)
    handler = ActivityHandler(out, clock)
    logging.getLogger("ezviz_monitor").addHandler(handler)
    server = Server(project, out, clock)

    def on_signal(signum: int, _frame: Any) -> None:
        server.stop.set()

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)
    try:
        return server.run(sys.stdin)
    finally:
        logging.getLogger("ezviz_monitor").removeHandler(handler)
