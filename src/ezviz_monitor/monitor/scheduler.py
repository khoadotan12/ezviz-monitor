"""Vòng lặp tick theo giờ thật (R9, FR-002, FR-003): job theo chu kỳ, phát hiện Mac vừa thức dậy, heartbeat."""

from __future__ import annotations

import logging
import threading
import time
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Callable

from ezviz_monitor.clock import Clock, iso
from ezviz_monitor.ezviz.errors import AuthError, RateLimitError

log = logging.getLogger(__name__)

HEARTBEAT_NAME = ".heartbeat"
HEARTBEAT_EVERY = timedelta(minutes=1)
MAX_API_BACKOFF = timedelta(minutes=15)


@dataclass
class Job:
    name: str
    interval: timedelta
    fn: Callable[[], object]
    skip_on_wake: bool = False
    next_run: datetime | None = None
    api_backoff: timedelta = field(default_factory=timedelta)


def write_heartbeat(data_dir: Path, now: datetime) -> None:
    data_dir.mkdir(parents=True, exist_ok=True)
    tmp = data_dir / (HEARTBEAT_NAME + ".tmp")
    tmp.write_text(iso(now) + "\n", encoding="utf-8")
    tmp.replace(data_dir / HEARTBEAT_NAME)


class Scheduler:
    def __init__(
        self,
        clock: Clock,
        data_dir: Path,
        wake_threshold: timedelta,
        on_api_error: Callable[[Exception | None], None] | None = None,
    ) -> None:
        self.clock = clock
        self.data_dir = data_dir
        self.wake_threshold = wake_threshold
        self.jobs: list[Job] = []
        self.wake_handlers: list[Callable[[], object]] = []
        self.on_api_error = on_api_error
        self._last_tick: datetime | None = None
        self._last_heartbeat: datetime | None = None
        self.stop_event = threading.Event()

    def add_job(
        self, name: str, interval_seconds: float, fn: Callable[[], object], *, skip_on_wake: bool = False,
        run_immediately: bool = True,
    ) -> Job:
        interval = timedelta(seconds=interval_seconds)
        now = self.clock.now()
        job = Job(name, interval, fn, skip_on_wake, now if run_immediately else now + interval)
        self.jobs.append(job)
        return job

    def on_wake(self, handler: Callable[[], object]) -> None:
        self.wake_handlers.append(handler)

    def heartbeat(self) -> None:
        now = self.clock.now()
        write_heartbeat(self.data_dir, now)
        self._last_heartbeat = now

    def tick(self) -> None:
        now = self.clock.now()
        woke = self._last_tick is not None and now - self._last_tick > self.wake_threshold
        self._last_tick = now
        if self._last_heartbeat is None or now - self._last_heartbeat >= HEARTBEAT_EVERY:
            try:
                self.heartbeat()
            except OSError as exc:
                log.error("Không ghi được heartbeat vào %s: %s", self.data_dir, exc)
        if woke:
            log.info("Mac vừa thức dậy: chạy bắt kịp trước")
            for handler in self.wake_handlers:
                self._safe(handler.__name__ if hasattr(handler, "__name__") else "wake", handler)
            for job in self.jobs:
                if job.skip_on_wake:
                    job.next_run = now + job.interval
        for job in self.jobs:
            if job.next_run is not None and now >= job.next_run:
                ok = self._run_job(job)
                job.next_run = now + (job.interval if ok else max(job.interval, job.api_backoff))

    def _run_job(self, job: Job) -> bool:
        try:
            job.fn()
        except (AuthError, RateLimitError) as exc:
            job.api_backoff = min(MAX_API_BACKOFF, max(job.interval, job.api_backoff * 2 or job.interval * 2))
            log.warning("Job %s gặp lỗi EZVIZ %s; giãn chu kỳ tới %s", job.name, exc, job.api_backoff)
            if self.on_api_error:
                self.on_api_error(exc)
            return False
        except Exception as exc:
            log.exception("Job %s lỗi (%s: %s); sẽ thử lại ở chu kỳ sau", job.name, type(exc).__name__, exc)
            return True
        if job.api_backoff:
            job.api_backoff = timedelta()
            if self.on_api_error and not any(j.api_backoff for j in self.jobs):
                self.on_api_error(None)
        return True

    def _safe(self, name: str, fn: Callable[[], object]) -> None:
        try:
            fn()
        except Exception:
            log.exception("%s lỗi", name)

    def run_forever(self, tick_seconds: float = 5.0) -> None:
        while not self.stop_event.is_set():
            self.tick()
            self.stop_event.wait(tick_seconds)

    def stop(self) -> None:
        self.stop_event.set()


def sleep(seconds: float) -> None:  # pragma: no cover - để test thay thế được
    time.sleep(seconds)
