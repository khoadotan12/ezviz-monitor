"""Sức khoẻ camera: online/offline (R3, FR-012, SC-006), thẻ nhớ (R4, FR-013) và ổ đĩa (FR-014)."""

from __future__ import annotations

import logging
from typing import Any

from ezviz_monitor.clock import Clock, hm, iso, parse_iso
from ezviz_monitor.config import Camera, Config
from ezviz_monitor.ezviz.client import EzvizClient
from ezviz_monitor.monitor.modes import Modes
from ezviz_monitor.notify.dispatcher import Dispatcher, Notification
from ezviz_monitor.store.events_log import EventsLog, build_record, status_abnormal
from ezviz_monitor.store.state import StateDB

log = logging.getLogger(__name__)


class HealthService:
    def __init__(
        self,
        config: Config,
        client: EzvizClient,
        state: StateDB,
        events: EventsLog,
        modes: Modes,
        clock: Clock,
        dispatcher: Dispatcher,
    ) -> None:
        self.config = config
        self.client = client
        self.state = state
        self.events = events
        self.modes = modes
        self.clock = clock
        self.dispatcher = dispatcher
        self._disk_alert_date: str | None = None

    def status_record(
        self, camera: Camera, status_kind: str, detail: str, camera_online: bool | None
    ) -> dict[str, Any]:
        now = self.clock.now()
        window = self.modes.window_for(now)
        record = build_record(
            type="status",
            camera=camera.name,
            device_serial=camera.serial,
            when=now,
            window=window,
            abnormal=status_abnormal(status_kind, window),
            source="live",
            camera_online=camera_online,
            status_kind=status_kind,
            detail=detail,
        )
        self.events.append(record)
        return record

    def check_online(self) -> list[dict[str, Any]]:
        """Gọi `device/list` một lần cho mọi camera; chỉ ghi và báo khi trạng thái đổi."""
        now = self.clock.now()
        devices = {d.serial: d for d in self.client.device_list()}
        records: list[dict[str, Any]] = []
        for camera in self.config.enabled_cameras:
            st = self.state.get_camera_state(camera.serial)
            device = devices.get(camera.serial)
            if device is None:
                if not st["missing_from_account"]:
                    log.warning("%s không còn trong tài khoản EZVIZ; ngừng theo dõi", camera.name)
                    self.state.update_camera_state(camera.serial, name=camera.name, missing_from_account=1)
                    records.append(
                        self.status_record(camera, "removed_from_account", "Camera không còn trong tài khoản EZVIZ",
                                           None)
                    )
                    self.dispatcher.send(
                        Notification(
                            title=f"❓ {camera.name} không còn trong tài khoản EZVIZ",
                            body="Đã ngừng theo dõi camera này. Chạy lại setup nếu bạn đã chuyển camera sang tài khoản khác.",
                        )
                    )
                continue
            online = device.online
            prev = st.get("online")
            fields: dict[str, Any] = {"name": camera.name, "online": int(online), "encrypted": device.is_encrypt,
                                      "model": device.model or None}
            if st["missing_from_account"]:
                fields["missing_from_account"] = 0
            if online:
                fields["last_online_at"] = iso(now)
            self.state.update_camera_state(camera.serial, **fields)
            if prev is None:
                # Lần đầu biết trạng thái: ghi 1 bản ghi, không báo.
                kind = "online" if online else "offline"
                log.info("%s đang %s", camera.name, kind)
                records.append(self.status_record(camera, kind, "Trạng thái ban đầu", online))
                continue
            if bool(prev) == online:
                continue
            if online:
                log.info("%s online trở lại", camera.name)
            else:
                log.warning("%s mất kết nối (offline). Kiểm tra nguồn điện và wifi của camera", camera.name)
            if online:
                since = st.get("last_online_at")
                minutes = ""
                if since:
                    lost = round((now - parse_iso(since)).total_seconds() / 60)
                    minutes = f" · mất kết nối {lost} phút"
                records.append(self.status_record(camera, "online", "Camera online trở lại", True))
                self.dispatcher.send(Notification(title=f"✅ {camera.name} online trở lại ({hm(now)}{minutes})"))
            else:
                since = st.get("last_online_at")
                since_text = hm(parse_iso(since)) if since else hm(now)
                records.append(self.status_record(camera, "offline", f"Camera offline từ {since_text}", False))
                self.dispatcher.send(Notification(title=f"📴 {camera.name} offline (từ {since_text})"))
        return records

    # ------------------------------------------------------------ thẻ nhớ và ổ đĩa (US5)

    def check_sd(self) -> list[dict[str, Any]]:
        """Kiểm tra thẻ nhớ mỗi camera (T089, FR-013, FR-014, FR-039): ghi và báo khi trạng thái đổi."""
        from ezviz_monitor.ezviz.errors import AuthError, EzvizError, RateLimitError

        now = self.clock.now()
        records: list[dict[str, Any]] = []
        for camera in self.config.enabled_cameras:
            st = self.state.get_camera_state(camera.serial)
            if st.get("missing_from_account") or st.get("online") == 0:
                continue
            try:
                status = self.client.device_status(camera.serial, camera.channel)
            except (AuthError, RateLimitError):
                raise
            except EzvizError as exc:
                log.warning("%s: không đọc được trạng thái thẻ nhớ: %s", camera.name, exc)
                continue
            kind = sd_kind(status.disk_num, status.disk_state)
            if kind is None:
                continue
            prev_ok, prev_num, prev_state = st.get("disk_ok"), st.get("disk_num"), st.get("disk_state")
            prev_kind = None if prev_ok is None else sd_kind(int(prev_num or 0), str(prev_state or ""))
            self.state.update_camera_state(camera.serial, name=camera.name, disk_num=status.disk_num,
                                           disk_state=status.disk_state, disk_ok=int(kind == "sd_ok"),
                                           last_sd_check_at=iso(now))
            if kind == prev_kind or (prev_kind is None and kind == "sd_ok"):
                continue
            if kind == "no_sd":
                detail = "Không thấy thẻ nhớ"
                title = f"💾 {camera.name}: không có thẻ nhớ — camera không ghi hình vào thẻ"
            elif kind == "sd_error":
                reasons = sorted({SD_STATE_TEXT.get(ch, f"mã {ch}") for ch in status.disk_state if ch not in "0-"})
                detail = f"Thẻ nhớ lỗi ({', '.join(reasons)})"
                title = f"💾 {camera.name}: thẻ nhớ lỗi ({', '.join(reasons)}) — camera có thể không ghi hình"
            else:
                detail = "Thẻ nhớ bình thường trở lại"
                title = f"✅ {camera.name}: thẻ nhớ bình thường trở lại"
            log.log(logging.INFO if kind == "sd_ok" else logging.WARNING, "%s: %s", camera.name, detail)
            records.append(self.status_record(camera, kind, detail, True))
            self.dispatcher.send(Notification(title=title))
        return records


    def check_disk_space(self) -> bool:
        """Cảnh báo ổ đĩa của Mac sắp đầy, tối đa 1 tin mỗi ngày (T090, FR-014). Trả về True nếu đã gửi."""
        import shutil

        from ezviz_monitor.clock import date_str

        path = self.config.data_dir
        while not path.exists() and path != path.parent:
            path = path.parent
        try:
            free_gb = shutil.disk_usage(path).free / 1024**3
        except OSError as exc:
            log.warning("Không đọc được dung lượng ổ đĩa: %s", exc)
            return False
        today = date_str(self.clock.now())
        if free_gb >= self.config.disk.min_free_gb or self._disk_alert_date == today:
            return False
        self._disk_alert_date = today
        log.warning("Ổ đĩa chỉ còn %.1f GB trống", free_gb)
        self.dispatcher.send(Notification(
            title=f"💽 Ổ đĩa Mac chỉ còn {free_gb:.1f} GB trống (< {self.config.disk.min_free_gb:g} GB)",
            body="Tool tạm dừng lưu ảnh mới khi ổ đầy. Xoá bớt file hoặc giảm số ngày lưu dữ liệu.",
        ))
        return True


SD_STATE_TEXT = {"1": "sai loại thẻ", "2": "chưa format", "3": "đang format"}


def sd_kind(disk_num: int, disk_state: str) -> str | None:
    """`no_sd`, `sd_error`, `sd_ok`, hoặc None nếu camera không báo (R4)."""
    if disk_num < 0:
        return None
    if disk_num == 0:
        return "no_sd"
    if any(ch not in "0-" for ch in disk_state):
        return "sd_error"
    return "sd_ok"
