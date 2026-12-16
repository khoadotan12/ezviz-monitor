"""Lệnh thiết lập tương tác (US1, FR-033…FR-038)."""

from __future__ import annotations

import getpass
import os
import tomllib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

import httpx
import tomli_w
from dotenv import set_key

from ezviz_monitor import launchd
from ezviz_monitor.clock import Clock, SystemClock
from ezviz_monitor.config import (
    CAMERA_NAME_RE,
    ConfigError,
    Secrets,
    default_camera_name,
    load_secrets,
    log_dir,
    parse_config,
)
from ezviz_monitor.ezviz.client import Device, EzvizClient
from ezviz_monitor.ezviz.errors import AuthError, EzvizError
from ezviz_monitor.logging_setup import mask_tail, register_secret
from ezviz_monitor.net import http_client
from ezviz_monitor.notify.telegram import TelegramClient, TelegramConfigError, TelegramError

SECTIONS = ("ezviz", "cameras", "telegram", "autostart")


class SetupAbort(Exception):
    def __init__(self, code: int, message: str = "") -> None:
        self.code = code
        super().__init__(message)


@dataclass
class SetupResult:
    missing: list[str] = field(default_factory=list)


def replace_cameras_block(text: str, cameras: list[dict[str, Any]]) -> str:
    """Chỉ thay các khối `[[cameras]]`; mọi dòng khác, kể cả chú thích, giữ nguyên (T043)."""
    out: list[str] = []
    insert_at: int | None = None
    in_block = False
    for line in text.splitlines(keepends=True):
        stripped = line.strip()
        if stripped.startswith("[[cameras]]"):
            in_block = True
            if insert_at is None:
                insert_at = len(out)
            continue
        if in_block and stripped.startswith("["):
            in_block = False
        if in_block:
            continue
        out.append(line)
    block = tomli_w.dumps({"cameras": cameras})
    if insert_at is None:
        if out and not out[-1].endswith("\n"):
            out.append("\n")
        if out and out[-1].strip():
            out.append("\n")
        insert_at = len(out)
    elif insert_at < len(out):
        block += "\n"
    out.insert(insert_at, block)
    return "".join(out)


class SetupWizard:
    def __init__(
        self,
        project: Path,
        clock: Clock | None = None,
        http: httpx.Client | None = None,
        input_fn: Callable[[str], str] = input,
        getpass_fn: Callable[[str], str] = getpass.getpass,
        out: Callable[[str], None] = print,
        launchd_module: Any = launchd,
        state: Any = None,
    ) -> None:
        self.project = project
        self.clock = clock or SystemClock()
        self.http = http or http_client(timeout=30, follow_redirects=True)
        self.input = input_fn
        self.getpass = getpass_fn
        self.out = out
        self.launchd = launchd_module
        self._state = state
        self.secrets: Secrets | None = None
        self.client: EzvizClient | None = None
        self.devices: list[Device] = []
        self.result = SetupResult()

    # ------------------------------------------------------------ tiện ích

    def ask(self, prompt: str, default: str = "") -> str:
        suffix = f" [{default}]" if default else ""
        answer = self.input(f"  {prompt}{suffix}: ").strip()
        return answer or default

    def yes(self, prompt: str, default: bool = False) -> bool:
        hint = "[Y/n]" if default else "[y/N]"
        answer = self.input(f"  {prompt} {hint} ").strip().lower()
        return default if not answer else answer in ("y", "yes", "c", "co", "có")

    @property
    def config_path(self) -> Path:
        return self.project / "config.toml"

    def _state_db(self) -> Any:
        if self._state is None:
            from ezviz_monitor.app import open_state

            self._state = open_state(self.clock)
        return self._state

    def current_config_raw(self) -> dict[str, Any]:
        if not self.config_path.exists():
            return {}
        try:
            return tomllib.loads(self.config_path.read_text(encoding="utf-8"))
        except tomllib.TOMLDecodeError:
            return {}

    # ------------------------------------------------------------ chạy

    def run(self, section: str | None = None) -> int:
        try:
            if section in (None, "ezviz", "cameras"):
                self.step_ezviz(quiet=section == "cameras")
            if section in (None, "cameras"):
                self.step_cameras()
                self.step_encryption()
            if section in (None, "telegram"):
                self.step_telegram()
            if section in (None, "autostart"):
                self.step_autostart()
            if section is None:
                self.summary()
        except SetupAbort as exc:
            if str(exc):
                self.out(str(exc))
            return exc.code
        return 0

    # ------------------------------------------------------------ [1/6] tài khoản EZVIZ

    def step_ezviz(self, quiet: bool = False) -> None:
        if not quiet:
            self.out("[1/6] Tài khoản EZVIZ")
        try:
            self.secrets = load_secrets(self.project)
        except ConfigError as exc:
            raise SetupAbort(
                2,
                f"  ✘ {exc}\n  Xem docs/huong-dan-thiet-lap.md (bước 2) để lấy appKey/appSecret.",
            ) from None
        if not quiet:
            self.out(
                f"  ✔ Đã đọc EZVIZ_APP_KEY ({mask_tail(self.secrets.ezviz_app_key)}) và EZVIZ_APP_SECRET từ .env"
            )
        self.client = EzvizClient(self.secrets, self._state_db(), self.clock, self.http)
        try:
            token = self.client.refresh_token()
            self.devices = self.client.device_list()
        except AuthError as exc:
            raise SetupAbort(3, f"  ✘ {exc.message}. {exc.hint}") from None
        except EzvizError as exc:
            raise SetupAbort(1, f"  ✘ EZVIZ báo lỗi: {exc}") from None
        except httpx.HTTPError as exc:
            raise SetupAbort(1, f"  ✘ Không kết nối được EZVIZ ({type(exc).__name__}). Kiểm tra mạng rồi thử lại.") from None
        if not quiet:
            area = token["area_domain"].replace("https://", "")
            self.out(f"  ✔ Lấy token thành công · vùng: {area}")
        if not self.devices:
            raise SetupAbort(
                1,
                "  ✘ Tài khoản developer không thấy camera nào.\n"
                "    • Bạn cần đăng ký EZVIZ Open Platform bằng CHÍNH tài khoản app EZVIZ đang có camera.\n"
                "    • Kiểm tra đúng khu vực (region) khi đăng ký; sai khu vực thì token vẫn lấy được nhưng không thấy camera.\n"
                "    Xem docs/huong-dan-thiet-lap.md, bước 1.",
            )

    # ------------------------------------------------------------ [2/6] chọn camera

    def step_cameras(self) -> None:
        raw = self.current_config_raw()
        current = {c.get("serial"): c for c in raw.get("cameras", []) if isinstance(c, dict)}
        self.out(f"\n[2/6] Chọn camera cần theo dõi — tài khoản có {len(self.devices)} camera:")
        self.out("   #  Tên trong app          Serial        Model    Online  Mã hoá  Đang theo dõi")
        for i, d in enumerate(self.devices, start=1):
            watched = "✔" if d.serial in current and current[d.serial].get("enabled", True) else "—"
            self.out(
                f"  {i:>2}  {d.name[:22]:<22} {d.serial:<13} {d.model[:8]:<8} {'✔' if d.online else '✘':<7} "
                f"{'có' if d.is_encrypt else '—':<7} {watched}"
            )
        default_sel = ",".join(
            str(i) for i, d in enumerate(self.devices, start=1)
            if d.serial in current and current[d.serial].get("enabled", True)
        )
        selected = self._ask_selection(default_sel)
        cameras: list[dict[str, Any]] = []
        taken: set[str] = set()
        for d in selected:
            existing = current.get(d.serial, {})
            suggestion = existing.get("name") or default_camera_name(d.name, d.model, d.serial, taken)
            while True:
                name = self.ask(f'Tên ngắn cho "{d.name}"', suggestion)
                if CAMERA_NAME_RE.fullmatch(name) and name not in taken:
                    break
                self.out("  ✘ Tên chỉ gồm chữ không dấu, số, '_' hoặc '-', dài 1–32 ký tự, không trùng.")
            taken.add(name)
            cam: dict[str, Any] = {"name": name, "serial": d.serial, "channel": int(existing.get("channel", 1))}
            cameras.append(cam)
        names = [c["name"] for c in cameras]
        current_door = next(
            (c["name"] for c in cameras if current.get(c["serial"], {}).get("door")), names[0]
        )
        while True:
            door = self.ask("Camera nào hướng ra cửa (đếm khách)?", current_door)
            if door in names:
                break
            self.out(f"  ✘ Chọn một trong: {', '.join(names)}")
        door_cam = next(c for c in cameras if c["name"] == door)
        old_desc = current.get(door_cam["serial"], {}).get("door_description", "")
        door_cam["door"] = True
        door_cam["door_description"] = self.ask("Mô tả vị trí cửa", old_desc)
        for cam in cameras:
            cam.setdefault("door", False)
        self.write_cameras(cameras)
        self.out(f"  ✔ Đã lưu {len(cameras)} camera vào config.toml (camera cửa: {door})")

    def _ask_selection(self, default: str) -> list[Device]:
        by_serial = {d.serial.upper(): d for d in self.devices}
        while True:
            answer = self.ask("Nhập số thứ tự (vd 1,2) hoặc serial, cách nhau bằng dấu phẩy", default)
            tokens = [t.strip() for t in answer.replace(" ", ",").split(",") if t.strip()]
            chosen: list[Device] = []
            errors: list[str] = []
            for token in tokens:
                if token.isdigit() and 1 <= int(token) <= len(self.devices):
                    device = self.devices[int(token) - 1]
                elif token.upper() in by_serial:
                    device = by_serial[token.upper()]
                else:
                    errors.append(f"'{token}' không phải số thứ tự hợp lệ hay serial trong tài khoản này")
                    continue
                if device not in chosen:
                    chosen.append(device)
            if errors:
                for e in errors:
                    self.out(f"  ✘ {e}")
                continue
            if not chosen:
                self.out("  ✘ Cần chọn ít nhất 1 camera.")
                continue
            return chosen

    def write_cameras(self, cameras: list[dict[str, Any]]) -> None:
        if self.config_path.exists():
            text = self.config_path.read_text(encoding="utf-8")
        elif (self.project / "config.example.toml").exists():
            text = (self.project / "config.example.toml").read_text(encoding="utf-8")
        else:
            text = 'data_dir = "data"\n'
        new_text = replace_cameras_block(text, cameras)
        parse_config(tomllib.loads(new_text), self.project)  # kiểm tra trước khi ghi
        tmp = self.config_path.with_name("config.toml.tmp")
        tmp.write_text(new_text, encoding="utf-8")
        os.replace(tmp, self.config_path)

    # ------------------------------------------------------------ [3/6] mã hoá

    def step_encryption(self) -> None:
        assert self.client and self.secrets
        self.out("\n[3/6] Mã hoá video")
        raw = self.current_config_raw()
        watched = {c["serial"]: c["name"] for c in raw.get("cameras", [])}
        encrypted = [d for d in self.devices if d.serial in watched and d.is_encrypt]
        if not encrypted:
            self.out("  ✔ Không camera nào đang bật mã hoá video")
            return
        for d in encrypted:
            name = watched[d.serial]
            self.out(f"  ⚠ {name} đang bật mã hoá video: ảnh và clip của camera này sẽ không dùng được.")
            if not self.yes("Tắt ngay bằng mã xác minh (6 chữ in hoa dưới đáy camera)?"):
                self.out(
                    "    Tự tắt trong app EZVIZ: chọn camera → ⚙ Cài đặt → Mã hoá video (Image Encryption) → tắt."
                )
                self.result.missing.append(f"tắt mã hoá video của {name}")
                continue
            code = self.secrets.validate_code(name) or self.getpass("  Mã xác minh (không hiện khi gõ): ").strip()
            register_secret(code)
            try:
                self.client.encrypt_off(d.serial, code)
                self.out(f"  ✔ Đã tắt mã hoá video của {name}")
            except EzvizError as exc:
                self.out(f"  ✘ Không tắt được mã hoá của {name}: {exc.message}. Kiểm tra lại mã xác minh.")
                self.result.missing.append(f"tắt mã hoá video của {name}")

    # ------------------------------------------------------------ [4-5/6] Telegram

    def step_telegram(self) -> None:
        self.out("\n[4/6] Telegram")
        secrets = load_secrets(self.project, require_ezviz=False)
        if not secrets.telegram_bot_token:
            self.out(
                "  ⚠ Chưa có TELEGRAM_BOT_TOKEN trong .env. Mở Telegram, nhắn @BotFather lệnh /newbot, "
                "dán token vào .env rồi chạy: uv run ezviz-monitor setup --section telegram"
            )
            self.result.missing.append("cấu hình Telegram")
            return
        tg = TelegramClient(secrets.telegram_bot_token, secrets.telegram_chat_id, self.http)
        try:
            if not secrets.telegram_chat_id:
                self.input("  Mở Telegram, nhắn /start cho bot của bạn rồi nhấn Enter… ")
                chat_id = tg.latest_chat_id()
                if not chat_id:
                    self.out("  ✘ Chưa thấy tin nhắn nào gửi cho bot. Nhắn /start rồi chạy lại bước này.")
                    self.result.missing.append("chat ID Telegram")
                    return
                register_secret(chat_id)
                set_key(str(self.project / ".env"), "TELEGRAM_CHAT_ID", chat_id, quote_mode="never")
                tg.chat_id = chat_id
                self.out("  ✔ Đã lấy chat ID và lưu vào .env")
            self.out("\n[5/6] Gửi tin thử")
            tg.send_message("✅ EZVIZ Monitor đã kết nối Telegram. Thông báo camera sẽ gửi về đây.")
            self.out("  ✔ Đã gửi tin thử — kiểm tra Telegram trên điện thoại")
        except TelegramConfigError as exc:
            self.out(f"  ✘ {exc}")
            self.result.missing.append("sửa cấu hình Telegram")
        except TelegramError as exc:
            self.out(f"  ✘ Không gửi được tin thử: {exc}")
            self.result.missing.append("gửi thử Telegram")

    # ------------------------------------------------------------ [6/6] tự chạy

    def step_autostart(self) -> None:
        self.out("\n[6/6] Tự chạy khi đăng nhập Mac")
        if getattr(self.launchd, "gui_app_installed", lambda: False)():
            self.out("  App EZVIZ Monitor đã được cài: bật 'Mở khi đăng nhập' trong Settings của app (không dùng LaunchAgent).")
            return
        if not self.yes("Bật tự chạy (LaunchAgent)?", default=True):
            self.result.missing.append("bật tự chạy (uv run ezviz-monitor install)")
            return
        raw = self.current_config_raw()
        try:
            config = parse_config(raw, self.project)
        except ConfigError as exc:
            self.out(f"  ✘ config.toml chưa hợp lệ ({exc}). Chạy lại bước chọn camera trước.")
            self.result.missing.append("sửa config.toml")
            return
        since = self.clock.now()
        logs = log_dir()
        self.launchd.build_app_bundle(self.project, config.data_dir)
        if self.launchd.plist_path().exists() and self.launchd.is_loaded():
            self.launchd.write_plist(self.project, logs)
            self.launchd.restart()
        else:
            self.launchd.write_plist(self.project, logs)
            self.launchd.start()
        self.out("  … đang chờ tiến trình nền ghi heartbeat (tối đa 90 giây)")
        check = self.launchd.wait_for_heartbeat(config.data_dir, since, logs)
        if check.ok:
            self.out("  ✔ Đã cài LaunchAgent · tiến trình đang chạy · ghi được vào data/")
        else:
            self.out(f"  ✘ {check.message}")
            self.result.missing.append("cấp quyền ghi cho tiến trình nền")

    # ------------------------------------------------------------ tóm tắt

    def summary(self) -> None:
        raw = self.current_config_raw()
        try:
            config = parse_config(raw, self.project)
        except ConfigError:
            self.out("\nChưa xong: config.toml chưa hợp lệ.")
            return
        secrets = load_secrets(self.project, require_ezviz=False)
        cams = ", ".join(f"{c.name}{' (cửa)' if c.door else ''}" for c in config.enabled_cameras)
        channels = "macOS + Telegram" if secrets.telegram_configured else "macOS (chưa có Telegram)"
        hours = f"{config.schedule.open_start:%H:%M}–{config.schedule.open_end:%H:%M}"
        self.out(f"\nCamera: {cams} · Giờ mở cửa {hours} · Thông báo: {channels}")
        self.out(f"Thư mục dữ liệu: {config.data_dir}")
        if self.result.missing:
            self.out("Còn thiếu: " + "; ".join(self.result.missing))
        else:
            self.out("Sẵn sàng.")
