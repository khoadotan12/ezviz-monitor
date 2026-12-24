"""Đọc `.env` và `config.toml`, kiểm tra theo data-model.md §1–2 (FR-024, FR-036)."""

from __future__ import annotations

import os
import re
import tomllib
import unicodedata
from dataclasses import dataclass, field
from datetime import time
from pathlib import Path
from typing import Any

from dotenv import dotenv_values

from ezviz_monitor.logging_setup import register_secret

DEFAULT_API_BASE = "https://open.ezvizlife.com"
DEFAULT_OPEN_END = "13:30"
DEFAULT_MEDIA_RETENTION_DAYS = 4  # hôm nay N: hỏi xoá ảnh và video từ ngày N-4 trở về trước
MIN_SNAPSHOT_SECONDS = 30
CAMERA_NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,32}$")


class ConfigError(Exception):
    """Cấu hình thiếu hoặc sai (mã thoát 2). Luôn kèm tên trường."""

    def __init__(self, field_name: str, message: str) -> None:
        self.field = field_name
        super().__init__(f"{field_name}: {message}")


# ---------------------------------------------------------------- đường dẫn


def project_dir() -> Path:
    env = os.environ.get("EZVIZ_MONITOR_PROJECT_DIR")
    return Path(env).expanduser().resolve() if env else Path.cwd().resolve()


def state_dir() -> Path:
    env = os.environ.get("EZVIZ_MONITOR_STATE_DIR")
    return Path(env).expanduser() if env else Path.home() / "Library/Application Support/ezviz-monitor"


def log_dir() -> Path:
    env = os.environ.get("EZVIZ_MONITOR_LOG_DIR")
    return Path(env).expanduser() if env else Path.home() / "Library/Logs/ezviz-monitor"


# ---------------------------------------------------------------- secrets


@dataclass(frozen=True)
class Secrets:
    ezviz_app_key: str
    ezviz_app_secret: str
    ezviz_api_base: str = DEFAULT_API_BASE
    telegram_bot_token: str = ""
    telegram_chat_id: str = ""
    validate_codes: dict[str, str] = field(default_factory=dict)

    @property
    def telegram_configured(self) -> bool:
        return bool(self.telegram_bot_token and self.telegram_chat_id)

    def validate_code(self, camera_name: str) -> str:
        return self.validate_codes.get(camera_name.upper(), "")


def read_env(project: Path) -> dict[str, str]:
    path = project / ".env"
    values = {k: (v or "") for k, v in dotenv_values(path).items()} if path.exists() else {}
    return {k: v.strip() for k, v in values.items()}


def load_secrets(project: Path, require_ezviz: bool = True) -> Secrets:
    values = read_env(project)
    for value in values.values():
        register_secret(value)
    key = values.get("EZVIZ_APP_KEY", "")
    secret = values.get("EZVIZ_APP_SECRET", "")
    if require_ezviz:
        if not (project / ".env").exists():
            raise ConfigError(".env", "không tìm thấy file. Chạy: cp .env.example .env rồi điền appKey/appSecret.")
        if not key:
            raise ConfigError("EZVIZ_APP_KEY", "chưa điền trong .env")
        if not secret:
            raise ConfigError("EZVIZ_APP_SECRET", "chưa điền trong .env")
    codes = {
        k[len("EZVIZ_VALIDATE_CODE_") :].upper(): v
        for k, v in values.items()
        if k.startswith("EZVIZ_VALIDATE_CODE_") and v
    }
    return Secrets(
        ezviz_app_key=key,
        ezviz_app_secret=secret,
        ezviz_api_base=(values.get("EZVIZ_API_BASE") or DEFAULT_API_BASE).rstrip("/"),
        telegram_bot_token=values.get("TELEGRAM_BOT_TOKEN", ""),
        telegram_chat_id=values.get("TELEGRAM_CHAT_ID", ""),
        validate_codes=codes,
    )


# ---------------------------------------------------------------- config


@dataclass(frozen=True)
class Schedule:
    open_start: time = time(6, 0)
    open_end: time = time(13, 30)
    daily_job_delay_minutes: int = 15
    alarm_poll_seconds: int = 60
    status_poll_seconds: int = 120
    sd_check_hours: int = 6
    snapshot_minutes: int = 15
    door_snapshot_seconds: int = 60


@dataclass(frozen=True)
class Abnormal:
    alarm_types: str | tuple[int, ...] = "all"
    notify_group_seconds: int = 60


@dataclass(frozen=True)
class Customer:
    person_alarm_types: str | tuple[int, ...] = "all"


@dataclass(frozen=True)
class Clips:
    enabled: bool = False
    pre_seconds: int = 5
    post_seconds: int = 10
    merge_gap_seconds: int = 10
    max_seconds: int = 60
    max_concurrent: int = 2
    height: int = 720
    fps: int = 10
    keep_source: bool = False


@dataclass(frozen=True)
class Disk:
    min_free_gb: float = 5.0


@dataclass(frozen=True)
class Playback:
    """Tự tải video thẻ nhớ theo khung 30 phút trong giờ mở cửa (005). Tắt riêng từng camera bằng `auto_playback`."""

    auto: bool = True


@dataclass(frozen=True)
class Notify:
    macos: bool = True
    telegram: bool = True


@dataclass(frozen=True)
class Camera:
    name: str
    serial: str
    channel: int = 1
    door: bool = False
    door_description: str = ""
    enabled: bool = True
    snapshot_seconds: int | None = None  # None = theo schedule.*; 0 = tắt chụp định kỳ
    auto_playback: bool = True  # tự tải video thẻ nhớ; độc lập với chụp ảnh định kỳ

    def snapshot_interval(self, schedule: "Schedule") -> int:
        """Chu kỳ chụp định kỳ (giây) của camera này; 0 = tắt."""
        if self.snapshot_seconds is not None:
            return self.snapshot_seconds
        return schedule.door_snapshot_seconds if self.door else schedule.snapshot_minutes * 60


@dataclass(frozen=True)
class Config:
    project_dir: Path
    data_dir: Path
    retention_days: int = 30
    media_retention_days: int = DEFAULT_MEDIA_RETENTION_DAYS
    schedule: Schedule = field(default_factory=Schedule)
    abnormal: Abnormal = field(default_factory=Abnormal)
    customer: Customer = field(default_factory=Customer)
    clips: Clips = field(default_factory=Clips)
    disk: Disk = field(default_factory=Disk)
    notify: Notify = field(default_factory=Notify)
    playback: Playback = field(default_factory=Playback)
    cameras: tuple[Camera, ...] = ()

    @property
    def auto_playback_cameras(self) -> tuple[Camera, ...]:
        """Camera được tự tải video thẻ nhớ: đang bật, không tắt riêng, và chức năng đang bật."""
        if not self.playback.auto:
            return ()
        return tuple(c for c in self.enabled_cameras if c.auto_playback)

    @property
    def enabled_cameras(self) -> tuple[Camera, ...]:
        return tuple(c for c in self.cameras if c.enabled)

    @property
    def door_camera(self) -> Camera | None:
        return next((c for c in self.enabled_cameras if c.door), None)

    def camera(self, name: str) -> Camera:
        for cam in self.cameras:
            if cam.name == name:
                return cam
        raise ConfigError("cameras", f"không có camera tên '{name}' trong config.toml")


def _int(section: dict[str, Any], key: str, default: int, path: str, minimum: int | None = None,
         maximum: int | None = None) -> int:
    value = section.get(key, default)
    if isinstance(value, bool) or not isinstance(value, int):
        raise ConfigError(path, "phải là số nguyên")
    if minimum is not None and value < minimum:
        raise ConfigError(path, f"phải ≥ {minimum}")
    if maximum is not None and value > maximum:
        raise ConfigError(path, f"phải ≤ {maximum}")
    return value


def _bool(section: dict[str, Any], key: str, default: bool, path: str) -> bool:
    value = section.get(key, default)
    if not isinstance(value, bool):
        raise ConfigError(path, "phải là true hoặc false")
    return value


def _hhmm(section: dict[str, Any], key: str, default: str, path: str) -> time:
    value = section.get(key, default)
    if not isinstance(value, str) or not re.fullmatch(r"\d{2}:\d{2}", value):
        raise ConfigError(path, 'phải có dạng "HH:MM"')
    try:
        return time.fromisoformat(value)
    except ValueError:
        raise ConfigError(path, 'giờ không hợp lệ, dạng "HH:MM"') from None


def _types(section: dict[str, Any], key: str, path: str) -> str | tuple[int, ...]:
    value = section.get(key, "all")
    if value == "all":
        return "all"
    if isinstance(value, list) and value and all(isinstance(v, int) and not isinstance(v, bool) for v in value):
        return tuple(value)
    raise ConfigError(path, 'phải là "all" hoặc danh sách mã số, ví dụ [10002, 10014]')


def _section(raw: dict[str, Any], name: str) -> dict[str, Any]:
    value = raw.get(name, {})
    if not isinstance(value, dict):
        raise ConfigError(name, "phải là một bảng [" + name + "]")
    return value


def parse_config(raw: dict[str, Any], project: Path) -> Config:
    data_dir_raw = raw.get("data_dir", "data")
    if not isinstance(data_dir_raw, str) or not data_dir_raw.strip():
        raise ConfigError("data_dir", "phải là đường dẫn")
    data_dir = Path(data_dir_raw).expanduser()
    if not data_dir.is_absolute():
        data_dir = project / data_dir
    data_dir = data_dir.resolve()
    if data_dir == project.resolve():
        raise ConfigError("data_dir", "không được trùng thư mục dự án (sẽ lộ .env khi đưa cho ChatGPT)")
    if (data_dir / ".env").exists():
        raise ConfigError("data_dir", "thư mục dữ liệu không được chứa .env")

    retention = _int(raw, "retention_days", 30, "retention_days", minimum=1)
    media_days = _int(raw, "media_retention_days", DEFAULT_MEDIA_RETENTION_DAYS, "media_retention_days",
                      minimum=1, maximum=365)

    s = _section(raw, "schedule")
    schedule = Schedule(
        open_start=_hhmm(s, "open_start", "06:00", "schedule.open_start"),
        open_end=_hhmm(s, "open_end", DEFAULT_OPEN_END, "schedule.open_end"),
        daily_job_delay_minutes=_int(s, "daily_job_delay_minutes", 15, "schedule.daily_job_delay_minutes", 0),
        alarm_poll_seconds=_int(s, "alarm_poll_seconds", 60, "schedule.alarm_poll_seconds", 30),
        status_poll_seconds=_int(s, "status_poll_seconds", 120, "schedule.status_poll_seconds", 60),
        sd_check_hours=_int(s, "sd_check_hours", 6, "schedule.sd_check_hours", 1),
        snapshot_minutes=_int(s, "snapshot_minutes", 15, "schedule.snapshot_minutes", 1),
        door_snapshot_seconds=_int(s, "door_snapshot_seconds", 60, "schedule.door_snapshot_seconds", 0),
    )
    if schedule.open_start >= schedule.open_end:
        raise ConfigError("schedule.open_start", "phải sớm hơn schedule.open_end (chưa hỗ trợ qua nửa đêm)")
    if 0 < schedule.door_snapshot_seconds < 30:
        raise ConfigError("schedule.door_snapshot_seconds", "phải là 0 (tắt) hoặc ≥ 30")

    a = _section(raw, "abnormal")
    abnormal = Abnormal(
        alarm_types=_types(a, "alarm_types", "abnormal.alarm_types"),
        notify_group_seconds=_int(a, "notify_group_seconds", 60, "abnormal.notify_group_seconds", 0),
    )
    customer = Customer(
        person_alarm_types=_types(_section(raw, "customer"), "person_alarm_types", "customer.person_alarm_types")
    )

    c = _section(raw, "clips")
    clips = Clips(
        enabled=_bool(c, "enabled", False, "clips.enabled"),
        pre_seconds=_int(c, "pre_seconds", 5, "clips.pre_seconds", 0),
        post_seconds=_int(c, "post_seconds", 10, "clips.post_seconds", 0),
        merge_gap_seconds=_int(c, "merge_gap_seconds", 10, "clips.merge_gap_seconds", 0),
        max_seconds=_int(c, "max_seconds", 60, "clips.max_seconds", 10, 300),
        max_concurrent=_int(c, "max_concurrent", 2, "clips.max_concurrent", 1, 2),
        height=_int(c, "height", 720, "clips.height", 1),
        fps=_int(c, "fps", 10, "clips.fps", 1),
        keep_source=_bool(c, "keep_source", False, "clips.keep_source"),
    )

    d = _section(raw, "disk")
    min_free = d.get("min_free_gb", 5)
    if isinstance(min_free, bool) or not isinstance(min_free, (int, float)) or min_free < 0:
        raise ConfigError("disk.min_free_gb", "phải là số ≥ 0")
    disk = Disk(min_free_gb=float(min_free))

    n = _section(raw, "notify")
    notify = Notify(macos=_bool(n, "macos", True, "notify.macos"), telegram=_bool(n, "telegram", True, "notify.telegram"))
    playback = Playback(auto=_bool(_section(raw, "playback"), "auto", True, "playback.auto"))

    cams_raw = raw.get("cameras", [])
    if not isinstance(cams_raw, list) or not cams_raw:
        raise ConfigError("cameras", "cần ít nhất 1 camera [[cameras]]. Chạy: uv run ezviz-monitor setup")
    cameras: list[Camera] = []
    names: set[str] = set()
    serials: set[str] = set()
    for i, cam in enumerate(cams_raw, start=1):
        p = f"cameras[{i}]"
        if not isinstance(cam, dict):
            raise ConfigError(p, "phải là một bảng [[cameras]]")
        name = cam.get("name")
        if not isinstance(name, str) or not CAMERA_NAME_RE.fullmatch(name):
            raise ConfigError(f"{p}.name", "chỉ gồm chữ không dấu, số, '_' hoặc '-', dài 1–32 ký tự")
        if name in names:
            raise ConfigError(f"{p}.name", f"tên '{name}' bị trùng")
        serial = cam.get("serial")
        if not isinstance(serial, str) or not serial.strip():
            raise ConfigError(f"{p}.serial", "chưa điền serial")
        if serial in serials:
            raise ConfigError(f"{p}.serial", f"serial '{serial}' bị trùng")
        desc = cam.get("door_description", "")
        if not isinstance(desc, str):
            raise ConfigError(f"{p}.door_description", "phải là chuỗi")
        snap = cam.get("snapshot_seconds")
        if snap is not None:
            snap = _int(cam, "snapshot_seconds", 0, f"{p}.snapshot_seconds", 0, 86400)
            if 0 < snap < MIN_SNAPSHOT_SECONDS:
                raise ConfigError(f"{p}.snapshot_seconds", f"phải là 0 (tắt) hoặc ≥ {MIN_SNAPSHOT_SECONDS}")
        names.add(name)
        serials.add(serial)
        cameras.append(
            Camera(
                name=name,
                serial=serial.strip(),
                channel=_int(cam, "channel", 1, f"{p}.channel", 1),
                door=_bool(cam, "door", False, f"{p}.door"),
                door_description=desc,
                enabled=_bool(cam, "enabled", True, f"{p}.enabled"),
                snapshot_seconds=snap,
                auto_playback=_bool(cam, "auto_playback", True, f"{p}.auto_playback"),
            )
        )
    enabled = [c for c in cameras if c.enabled]
    if not enabled:
        raise ConfigError("cameras", "cần ít nhất 1 camera có enabled = true")
    doors = [c for c in enabled if c.door]
    if len(doors) != 1:
        raise ConfigError(
            "cameras.door",
            f"cần đúng 1 camera hướng ra cửa (door = true) trong các camera đang bật, hiện có {len(doors)}",
        )
    return Config(
        project_dir=project,
        data_dir=data_dir,
        retention_days=retention,
        media_retention_days=media_days,
        schedule=schedule,
        abnormal=abnormal,
        customer=customer,
        clips=clips,
        disk=disk,
        notify=notify,
        playback=playback,
        cameras=tuple(cameras),
    )


def load_config(project: Path) -> Config:
    path = project / "config.toml"
    if not path.exists():
        raise ConfigError("config.toml", "không tìm thấy file. Chạy: uv run ezviz-monitor setup")
    try:
        raw = tomllib.loads(path.read_text(encoding="utf-8"))
    except tomllib.TOMLDecodeError as exc:
        raise ConfigError("config.toml", f"sai cú pháp TOML: {exc}") from None
    return parse_config(raw, project)


# ---------------------------------------------------------------- tên camera mặc định


def default_camera_name(app_name: str, model: str, serial: str, taken: set[str] | None = None) -> str:
    """Tên ngắn mặc định (data-model.md §2 Camera.name): bỏ dấu, khoảng trắng → _, tối đa 32 ký tự."""
    taken = taken or set()

    def clean(text: str) -> str:
        text = (text or "").replace("đ", "d").replace("Đ", "D")
        text = unicodedata.normalize("NFKD", text)
        text = "".join(ch for ch in text if not unicodedata.combining(ch))
        text = re.sub(r"\s+", "_", text.strip())
        text = re.sub(r"[^A-Za-z0-9_-]", "", text)
        return text[:32]

    base = clean(app_name) or clean(model) or clean(serial[-4:])
    if not base:
        base = "camera"
    name = base
    n = 2
    while name in taken:
        suffix = f"_{n}"
        name = base[: 32 - len(suffix)] + suffix
        n += 1
    return name
