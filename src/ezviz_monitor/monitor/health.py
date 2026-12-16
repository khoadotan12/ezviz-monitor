"""Sức khoẻ camera: online/offline (R3, FR-012, SC-006)."""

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
