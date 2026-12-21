"""`settings get/set` cho cửa sổ Settings của app (002 FR-114).

- Sửa `config.toml` theo từng dòng để giữ chú thích; kiểm tra bằng đúng `parse_config` trước khi ghi.
- Secret chỉ vào qua stdin và chỉ ghi vào `.env`; không bao giờ trả lại giá trị (chỉ `set`/`not_set`).
"""

from __future__ import annotations

import os
import re
import tomllib
from pathlib import Path
from typing import Any

from ezviz_monitor.config import (
    Config,
    ConfigError,
    load_config,
    log_dir,
    parse_config,
    read_env,
)
from ezviz_monitor.logging_setup import mask_tail

HEADER_RE = re.compile(r"^\s*\[")
VALUE_RE = r'("(?:[^"\\]|\\.)*"|\'[^\']*\'|[^\s#]+)'


class SettingsError(Exception):
    def __init__(self, field: str, message: str) -> None:
        self.field = field
        self.message = message
        super().__init__(f"{field}: {message}")


# ---------------------------------------------------------------- sửa TOML theo dòng


def toml_value(value: Any) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, str):
        return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'
    raise SettingsError("value", f"kiểu không hỗ trợ: {type(value).__name__}")


def _section_range(lines: list[str], table: str | None) -> tuple[int, int] | None:
    """[start, end) của các dòng thuộc bảng `table` (None = phần đầu file, trước bảng đầu tiên)."""
    if table is None:
        end = next((i for i, line in enumerate(lines) if HEADER_RE.match(line)), len(lines))
        return 0, end
    header = re.compile(rf"^\s*\[{re.escape(table)}\]\s*(#.*)?$")
    for i, line in enumerate(lines):
        if header.match(line):
            end = next((j for j in range(i + 1, len(lines)) if HEADER_RE.match(lines[j])), len(lines))
            return i + 1, end
    return None


def set_toml_key(text: str, table: str | None, key: str, value: Any) -> str:
    """Đặt `key = value` trong bảng `table`, giữ nguyên chú thích cuối dòng và mọi dòng khác."""
    lines = text.splitlines(keepends=True)
    rendered = toml_value(value)
    rng = _section_range(lines, table)
    if rng is None:
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        lines.append(f"\n[{table}]\n{key} = {rendered}\n")
        return "".join(lines)
    start, end = rng
    pattern = re.compile(rf"^(\s*{re.escape(key)}\s*=\s*){VALUE_RE}(.*)$", re.S)
    for i in range(start, end):
        m = pattern.match(lines[i])
        if m:
            lines[i] = f"{m.group(1)}{rendered}{m.group(3)}"
            if not lines[i].endswith("\n"):
                lines[i] += "\n"
            return "".join(lines)
    # Chưa có khoá: chèn sau dòng khoá cuối cùng của bảng (bỏ qua dòng trống ở cuối bảng).
    insert = end
    while insert > start and not lines[insert - 1].strip():
        insert -= 1
    lines.insert(insert, f"{key} = {rendered}\n")
    return "".join(lines)


# ---------------------------------------------------------------- get


def settings_get(project: Path, state: Any = None) -> dict[str, Any]:
    config = load_config(project)
    env = read_env(project)
    app_key = env.get("EZVIZ_APP_KEY", "")
    cameras = []
    for cam in config.cameras:
        st = state.get_camera_state(cam.serial) if state else {}
        cameras.append({
            "name": cam.name,
            "serial": cam.serial,
            "channel": cam.channel,
            "enabled": cam.enabled,
            "door": cam.door,
            "door_description": cam.door_description,
            "snapshot_seconds": cam.snapshot_seconds,
            "effective_snapshot_seconds": cam.snapshot_interval(config.schedule),
            "auto_playback": cam.auto_playback,
            "model": (st or {}).get("model"),
        })
    return {
        "project": str(project),
        "data_dir": str(config.data_dir),
        "log_dir": str(log_dir()),
        "retention_days": config.retention_days,
        "media_retention_hours": config.media_retention_hours,
        "playback_auto": config.playback.auto,
        "open_start": f"{config.schedule.open_start:%H:%M}",
        "open_end": f"{config.schedule.open_end:%H:%M}",
        "default_snapshot_seconds": config.schedule.snapshot_minutes * 60,
        "default_door_snapshot_seconds": config.schedule.door_snapshot_seconds,
        "min_snapshot_seconds": 30,
        "macos_notifications": config.notify.macos,
        "telegram_enabled": config.notify.telegram,
        "cameras": cameras,
        "secrets": {
            "ezviz_app_key": "set" if app_key else "not_set",
            "ezviz_app_key_tail": mask_tail(app_key) if app_key else None,
            "ezviz_app_secret": "set" if env.get("EZVIZ_APP_SECRET") else "not_set",
            "ezviz_api_base": env.get("EZVIZ_API_BASE") or None,
            "telegram_bot_token": "set" if env.get("TELEGRAM_BOT_TOKEN") else "not_set",
            "telegram_chat_id": "set" if env.get("TELEGRAM_CHAT_ID") else "not_set",
        },
    }


# ---------------------------------------------------------------- set


CAMERA_KEYS = ("name", "serial", "channel", "door", "door_description", "enabled", "snapshot_seconds",
               "auto_playback")


def _camera_block(cam: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for key in CAMERA_KEYS:
        if key in cam and cam[key] is not None and cam[key] != "":
            out[key] = cam[key]
    for key in ("enabled", "auto_playback"):
        if out.get(key) is True:
            out.pop(key)  # mặc định là true
    return out


def apply_settings(text: str, changes: dict[str, Any]) -> str:
    from ezviz_monitor.setup_wizard import replace_cameras_block

    simple = {
        "data_dir": (None, "data_dir"),
        "retention_days": (None, "retention_days"),
        "media_retention_hours": (None, "media_retention_hours"),
        "playback_auto": ("playback", "auto"),
        "open_start": ("schedule", "open_start"),
        "open_end": ("schedule", "open_end"),
        "macos_notifications": ("notify", "macos"),
        "telegram_enabled": ("notify", "telegram"),
    }
    for field, (table, key) in simple.items():
        if field in changes:
            text = set_toml_key(text, table, key, changes[field])
    if "cameras" in changes:
        cams = changes["cameras"]
        if not isinstance(cams, list) or not all(isinstance(c, dict) for c in cams):
            raise SettingsError("cameras", "phải là danh sách camera")
        text = replace_cameras_block(text, [_camera_block(c) for c in cams])
    return text


def validate_text(text: str, project: Path) -> Config:
    try:
        raw = tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        raise SettingsError("config.toml", f"sai cú pháp TOML: {exc}") from None
    try:
        return parse_config(raw, project)
    except ConfigError as exc:
        raise SettingsError(exc.field, str(exc).split(": ", 1)[-1]) from None


def _write_atomic(path: Path, text: str) -> None:
    tmp = path.with_name(path.name + ".tmp")
    mode = path.stat().st_mode & 0o777 if path.exists() else 0o600
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(text)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp, path)


def settings_set(project: Path, changes: dict[str, Any]) -> dict[str, Any]:
    """Áp dụng thay đổi; sai thì không ghi gì và trả lỗi theo trường."""
    if not isinstance(changes, dict):
        raise SettingsError("settings", "phải là một object JSON")
    unknown = set(changes) - {"data_dir", "retention_days", "media_retention_hours", "playback_auto", "open_start", "open_end", "macos_notifications",
                              "telegram_enabled", "cameras", "telegram_bot_token"}
    if unknown:
        raise SettingsError(sorted(unknown)[0], "không hỗ trợ")
    path = project / "config.toml"
    if not path.exists():
        raise SettingsError("config.toml", "không tìm thấy file. Chạy lệnh setup trước")
    before = path.read_text(encoding="utf-8")
    after = apply_settings(before, changes)
    validate_text(after, project)
    changed: list[str] = []
    if after != before:
        _write_atomic(path, after)
        changed.append("config.toml")
    token = changes.get("telegram_bot_token")
    if token is not None:
        if not isinstance(token, str) or (token and not re.fullmatch(r"\d+:[A-Za-z0-9_-]{20,}", token.strip())):
            raise SettingsError("telegram_bot_token", "không đúng dạng token của @BotFather (số:chuỗi)")
        from dotenv import set_key

        env_path = project / ".env"
        if not env_path.exists():
            raise SettingsError(".env", "không tìm thấy file .env")
        set_key(str(env_path), "TELEGRAM_BOT_TOKEN", token.strip(), quote_mode="never")
        if not token:
            set_key(str(env_path), "TELEGRAM_CHAT_ID", "", quote_mode="never")
        os.chmod(env_path, 0o600)
        changed.append(".env")
    return {"ok": True, "changed": changed}


def telegram_link(project: Path, http: Any = None) -> dict[str, Any]:
    """Lấy chat ID từ tin `/start` mới nhất gửi cho bot rồi gửi tin thử (như bước Telegram của `setup`)."""
    from dotenv import set_key

    from ezviz_monitor.config import load_secrets
    from ezviz_monitor.notify.telegram import TelegramClient, TelegramError

    secrets = load_secrets(project, require_ezviz=False)
    if not secrets.telegram_bot_token:
        return {"ok": False, "error": "Chưa có token bot. Tạo bot với @BotFather rồi dán token vào Settings."}
    tg = TelegramClient(secrets.telegram_bot_token, secrets.telegram_chat_id, http)
    try:
        chat_id = secrets.telegram_chat_id or tg.latest_chat_id()
        if not chat_id:
            return {"ok": False, "error": "Chưa thấy tin nhắn nào. Mở bot trong Telegram, gửi /start rồi bấm lại."}
        if chat_id != secrets.telegram_chat_id:
            set_key(str(project / ".env"), "TELEGRAM_CHAT_ID", chat_id, quote_mode="never")
            os.chmod(project / ".env", 0o600)
            tg = TelegramClient(secrets.telegram_bot_token, chat_id, http)
        tg.send_message("✅ EZVIZ Monitor đã kết nối Telegram. Thông báo camera sẽ gửi về đây.")
    except TelegramError as exc:
        return {"ok": False, "error": str(exc)}
    return {"ok": True}


def test_connection(project: Path, http: Any = None) -> dict[str, Any]:
    """Lấy token và danh sách camera của tài khoản (dùng cho nút Kiểm tra kết nối và chọn camera)."""
    from ezviz_monitor.clock import SystemClock
    from ezviz_monitor.config import load_secrets
    from ezviz_monitor.ezviz.client import EzvizClient, MemoryTokenStore
    from ezviz_monitor.ezviz.errors import EzvizError

    try:
        secrets = load_secrets(project)
        client = EzvizClient(secrets, MemoryTokenStore(), SystemClock(), http)
        devices = client.device_list()
    except ConfigError as exc:
        return {"ok": False, "error": str(exc)}
    except EzvizError as exc:
        return {"ok": False, "error": str(exc)}
    except OSError as exc:
        return {"ok": False, "error": f"không kết nối được EZVIZ: {exc}"}
    return {
        "ok": True,
        "api_base": secrets.ezviz_api_base,
        "cameras": [
            {"serial": d.serial, "name": d.name, "model": d.model, "online": d.online, "encrypted": bool(d.is_encrypt)}
            for d in devices
        ],
    }
