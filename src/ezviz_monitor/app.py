"""Nối các thành phần lại với nhau; dùng chung cho lệnh `run` và cho test tích hợp."""

from __future__ import annotations

import logging
from dataclasses import dataclass
from datetime import timedelta
from pathlib import Path
from typing import Callable

import httpx

from ezviz_monitor.clock import Clock, SystemClock, date_str
from ezviz_monitor.config import Config, Secrets, load_config, load_secrets, state_dir
from ezviz_monitor.ezviz.client import EzvizClient
from ezviz_monitor.ezviz.errors import AuthError
from ezviz_monitor.monitor.alarms import AlarmService
from ezviz_monitor.monitor.auto_playback import TICK_SECONDS as AUTO_PLAYBACK_TICK_SECONDS
from ezviz_monitor.monitor.auto_playback import AutoPlayback, SdRunner
from ezviz_monitor.monitor.clips import ClipRecorder, ClipService
from ezviz_monitor.monitor.daily import DailyJob
from ezviz_monitor.monitor.health import HealthService
from ezviz_monitor.monitor.media_retention import cleanup_media
from ezviz_monitor.monitor.modes import Modes
from ezviz_monitor.monitor.retention import cleanup
from ezviz_monitor.monitor.scheduler import Scheduler
from ezviz_monitor.monitor.snapshots import TICK_SECONDS as SNAPSHOT_TICK_SECONDS
from ezviz_monitor.monitor.snapshots import SnapshotService
from ezviz_monitor.net import http_client
from ezviz_monitor.notify.dispatcher import AbnormalGrouper, Dispatcher, Notification
from ezviz_monitor.notify.macos import MacNotifier
from ezviz_monitor.notify.telegram import TelegramClient
from ezviz_monitor.store.events_log import EventsLog
from ezviz_monitor.store.media import MediaStore
from ezviz_monitor.store.state import StateDB

log = logging.getLogger(__name__)

OUTBOX_FLUSH_SECONDS = 30
GROUP_FLUSH_SECONDS = 5
IMAGE_RETRY_SECONDS = 600
CLEANUP_SECONDS = 24 * 3600
DAILY_JOB_SECONDS = 60
DISK_CHECK_SECONDS = 600
MEDIA_CLEANUP_SECONDS = 3600


@dataclass
class App:
    config: Config
    secrets: Secrets
    clock: Clock
    state: StateDB
    events: EventsLog
    media: MediaStore
    modes: Modes
    client: EzvizClient
    dispatcher: Dispatcher
    grouper: AbnormalGrouper
    alarms: AlarmService
    health: HealthService
    scheduler: Scheduler
    snapshots: SnapshotService
    clips: ClipService
    daily: DailyJob
    auto_playback: AutoPlayback

    def media_cleanup(self) -> None:
        """Mỗi ngày một lần: xoá ảnh và video của ngày N-4; bỏ qua thư mục đang có lượt tải (005 §4)."""
        today = self.clock.now().date()
        if self.state.last_media_cleanup == date_str(today):
            return
        busy = self.auto_playback.busy_folders()
        cleanup_media(self.config.data_dir, today, self.config.media_retention_days,
                      busy=lambda folder: folder in busy)
        self.state.set_last_media_cleanup(date_str(today))


def open_state(clock: Clock) -> StateDB:
    return StateDB(state_dir() / "state.db", today=date_str(clock.now()))


def build_app(
    project: Path,
    clock: Clock | None = None,
    http: httpx.Client | None = None,
    mac_runner: Callable[..., object] | None = None,
    playback_runner: Callable[..., object] | None = None,
    playback_executor: object | None = None,
) -> App:
    clock = clock or SystemClock()
    secrets = load_secrets(project)
    config = load_config(project)
    http = http or http_client(timeout=30, follow_redirects=True)
    state = open_state(clock)
    events = EventsLog(config.data_dir / "events.jsonl")
    media = MediaStore(config.data_dir, http)
    modes = Modes(config)
    client = EzvizClient(secrets, state, clock, http)
    telegram = (
        TelegramClient(secrets.telegram_bot_token, secrets.telegram_chat_id, http)
        if secrets.telegram_configured
        else None
    )
    if not config.notify.telegram:
        telegram = None
    mac = MacNotifier(mac_runner) if config.notify.macos else SilentNotifier()
    dispatcher = Dispatcher(clock, state, config.data_dir, mac, telegram)
    grouper = AbnormalGrouper(dispatcher, clock, config.abnormal.notify_group_seconds)
    alarms = AlarmService(config, client, state, events, media, modes, clock, dispatcher, grouper)
    health = HealthService(config, client, state, events, modes, clock, dispatcher)
    alert = ApiAlert(dispatcher)
    scheduler = Scheduler(
        clock,
        config.data_dir,
        wake_threshold=timedelta(seconds=2 * config.schedule.alarm_poll_seconds),
        on_api_error=alert,
    )
    snapshots = SnapshotService(config, client, state, events, media, modes, clock)
    clips = ClipService(config, events, media, modes, clock, ClipRecorder(client, config))
    daily = DailyJob(config, state, events, modes, clock, dispatcher, clips)
    auto = AutoPlayback(config, state, clock, dispatcher, playback_runner or SdRunner(client, config.disk.min_free_gb),
                        executor=playback_executor)
    return App(config, secrets, clock, state, events, media, modes, client, dispatcher, grouper, alarms, health,
               scheduler, snapshots, clips, daily, auto)


class SilentNotifier:
    """Dùng khi tắt thông báo macOS trong Settings (`[notify] macos = false`)."""

    def notify(self, title: str, body: str) -> bool:
        return True


class ApiAlert:
    """Báo 1 tin khi gặp lỗi xác thực hoặc giới hạn gọi, và 1 tin khi hết lỗi (FR-014, R8)."""

    def __init__(self, dispatcher: Dispatcher) -> None:
        self.dispatcher = dispatcher
        self.active = False

    def __call__(self, exc: Exception | None) -> None:
        if exc is not None and not self.active:
            self.active = True
            kind = "xác thực" if isinstance(exc, AuthError) else "giới hạn lượt gọi"
            self.dispatcher.send(
                Notification(
                    title=f"⚠️ EZVIZ báo lỗi {kind}",
                    body=f"{exc}. Tool tạm giãn chu kỳ gọi API tới 15 phút.",
                )
            )
        elif exc is None and self.active:
            self.active = False
            self.dispatcher.send(Notification(title="✅ EZVIZ hoạt động lại bình thường"))


def register_jobs(app: App) -> None:
    """Đăng ký các job của lệnh `run` (T037, T056, T065, T080, T087)."""
    s = app.scheduler
    sched = app.config.schedule
    s.add_job("flush_outbox", OUTBOX_FLUSH_SECONDS, app.dispatcher.flush_outbox)
    # Bắt kịp chạy trước vòng lặp, nên poll đầu tiên chờ 1 chu kỳ.
    s.add_job("poll_alarms", sched.alarm_poll_seconds, app.alarms.poll, skip_on_wake=True, run_immediately=False)
    s.add_job("check_online", sched.status_poll_seconds, app.health.check_online)
    s.add_job("flush_groups", GROUP_FLUSH_SECONDS, app.grouper.flush)
    s.add_job("retry_images", IMAGE_RETRY_SECONDS, app.alarms.retry_images, run_immediately=False)
    s.add_job("cleanup", CLEANUP_SECONDS, lambda: cleanup(app.events, app.config.data_dir, app.clock.now(),
                                                          app.config.retention_days))
    s.add_job("snapshots", SNAPSHOT_TICK_SECONDS, app.snapshots.tick)
    # Thẻ nhớ: lúc khởi động và mỗi `sd_check_hours`; ổ đĩa Mac: mỗi 10 phút, tối đa 1 tin/ngày (T089–T091).
    s.add_job("check_sd", sched.sd_check_hours * 3600, app.health.check_sd)
    s.add_job("check_disk", DISK_CHECK_SECONDS, app.health.check_disk_space)
    # Job buổi sáng (US7): lượt `running` của tiến trình trước tính là một lượt thất bại.
    app.daily.recover()
    s.add_job("daily_job", DAILY_JOB_SECONDS, app.daily.tick, run_immediately=False)
    s.on_wake(app.alarms.catchup)
    # Video thẻ nhớ theo khung 30 phút (005): khung dở của lần trước được tải tiếp; thức dậy thì thử lại ngay.
    app.auto_playback.start()
    s.add_job("auto_playback", AUTO_PLAYBACK_TICK_SECONDS, app.auto_playback.tick)
    s.on_wake(app.auto_playback.on_wake)
    # Dọn ảnh và video ngày N-4 mỗi ngày một lần; job chạy mỗi giờ chỉ để biết đã sang ngày mới chưa.
    s.add_job("media_cleanup", MEDIA_CLEANUP_SECONDS, app.media_cleanup)
    s.on_wake(app.media_cleanup)
