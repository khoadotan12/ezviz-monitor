"""Client EZVIZ Open Platform (R2, R8; contracts/ezviz-api.md)."""

from __future__ import annotations

import logging
import threading
from dataclasses import dataclass
from typing import Any, Protocol

import httpx

from ezviz_monitor.clock import Clock
from ezviz_monitor.config import Secrets
from ezviz_monitor.ezviz.errors import EzvizError, RateLimitError, TokenExpired, error_for
from ezviz_monitor.logging_setup import register_secret
from ezviz_monitor.net import http_client

log = logging.getLogger(__name__)

TOKEN_REFRESH_MARGIN_MS = 24 * 3600 * 1000
MAX_BACKOFF_S = 15 * 60
PAGE_SIZE = 50


class TokenStore(Protocol):
    def get_token(self) -> dict[str, Any] | None: ...

    def save_token(self, access_token: str, area_domain: str, expire_at_ms: int) -> None: ...


class MemoryTokenStore:
    """Dùng cho các lệnh tra cứu không cần state DB."""

    def __init__(self) -> None:
        self._token: dict[str, Any] | None = None

    def get_token(self) -> dict[str, Any] | None:
        return self._token

    def save_token(self, access_token: str, area_domain: str, expire_at_ms: int) -> None:
        self._token = {"access_token": access_token, "area_domain": area_domain, "expire_at_ms": expire_at_ms}


@dataclass(frozen=True)
class Device:
    serial: str
    name: str
    status: int  # 1 online, 0 offline
    is_encrypt: int
    model: str = ""

    @property
    def online(self) -> bool:
        return self.status == 1


@dataclass(frozen=True)
class DeviceStatus:
    disk_num: int
    disk_state: str
    cloud_status: int


@dataclass(frozen=True)
class Alarm:
    alarm_id: str
    serial: str
    alarm_type: int
    alarm_name: str
    alarm_time_ms: int
    channel_no: int
    is_encrypt: int
    pic_url: str
    raw: dict[str, Any]

    @property
    def image_encrypted(self) -> bool:
        return self.is_encrypt == 1 or "isEncrypted=1" in (self.pic_url or "")


class EzvizClient:
    def __init__(self, secrets: Secrets, tokens: TokenStore, clock: Clock, http: httpx.Client | None = None) -> None:
        self.secrets = secrets
        self.tokens = tokens
        self.clock = clock
        self.http = http or http_client(timeout=30)
        self._backoff_s = 0
        self._blocked_until_ms = 0
        # Luồng tải video nền (005) gọi API song song với luồng chính: chỉ một luồng làm mới token.
        self._token_lock = threading.RLock()
        register_secret(secrets.ezviz_app_key)
        register_secret(secrets.ezviz_app_secret)
        existing = tokens.get_token()
        if existing:
            register_secret(existing.get("access_token"))

    # ------------------------------------------------------------ token

    def refresh_token(self) -> dict[str, Any]:
        url = f"{self.secrets.ezviz_api_base}/api/lapp/token/get"
        body = self._post(url, {"appKey": self.secrets.ezviz_app_key, "appSecret": self.secrets.ezviz_app_secret})
        data = body.get("data") or {}
        token = str(data.get("accessToken", ""))
        register_secret(token)
        area = str(data.get("areaDomain") or self.secrets.ezviz_api_base).rstrip("/")
        expire = int(data.get("expireTime") or (self.clock.now_ms() + 7 * 24 * 3600 * 1000))
        self.tokens.save_token(token, area, expire)
        log.info("Đã lấy token EZVIZ mới, vùng %s", area)
        return {"access_token": token, "area_domain": area, "expire_at_ms": expire}

    def _token(self) -> dict[str, Any]:
        with self._token_lock:
            token = self.tokens.get_token()
            if (not token or not token.get("access_token")
                    or token["expire_at_ms"] - self.clock.now_ms() < TOKEN_REFRESH_MARGIN_MS):
                token = self.refresh_token()
            return token

    @property
    def area_domain(self) -> str:
        return self._token()["area_domain"]

    # ------------------------------------------------------------ gọi API

    def _post(self, url: str, form: dict[str, Any]) -> dict[str, Any]:
        response = self.http.post(url, data={k: v for k, v in form.items() if v is not None})
        response.raise_for_status()
        body = response.json()
        code = str(body.get("code", ""))
        if code != "200":
            err = error_for(code, str(body.get("msg", "")))
            if isinstance(err, RateLimitError):
                self._note_rate_limit()
            raise err
        return body

    def _note_rate_limit(self) -> None:
        self._backoff_s = min(MAX_BACKOFF_S, max(60, self._backoff_s * 2))
        self._blocked_until_ms = self.clock.now_ms() + self._backoff_s * 1000
        log.warning("EZVIZ giới hạn lượt gọi, tạm dừng %d giây", self._backoff_s)

    @property
    def backoff_seconds(self) -> int:
        return self._backoff_s

    def call(self, path: str, **params: Any) -> dict[str, Any]:
        if self.clock.now_ms() < self._blocked_until_ms:
            raise RateLimitError("backoff", "Đang tạm dừng gọi EZVIZ do giới hạn lượt gọi", "Tool sẽ tự thử lại.")
        token = self._token()
        try:
            body = self._post(f"{token['area_domain']}{path}", {"accessToken": token["access_token"], **params})
        except TokenExpired:
            with self._token_lock:
                current = self.tokens.get_token()
                # Luồng khác vừa làm mới thì dùng token đó, không xin thêm token nữa.
                if current and current.get("access_token") != token["access_token"]:
                    token = current
                else:
                    token = self.refresh_token()
            body = self._post(f"{token['area_domain']}{path}", {"accessToken": token["access_token"], **params})
        self._backoff_s = 0
        return body

    def _paged(self, path: str, **params: Any) -> list[dict[str, Any]]:
        items: list[dict[str, Any]] = []
        page = 0
        while True:
            body = self.call(path, pageStart=page, pageSize=PAGE_SIZE, **params)
            data = body.get("data") or []
            items.extend(data)
            total = int((body.get("page") or {}).get("total", len(items)))
            if not data or len(items) >= total or len(data) < PAGE_SIZE:
                return items
            page += 1

    # ------------------------------------------------------------ endpoint 2–8

    def device_list(self) -> list[Device]:
        return [
            Device(
                serial=str(d.get("deviceSerial", "")),
                name=str(d.get("deviceName", "")),
                status=int(d.get("status", 0) or 0),
                is_encrypt=int(d.get("isEncrypt", 0) or 0),
                model=str(d.get("model") or d.get("deviceType") or ""),
            )
            for d in self._paged("/api/lapp/device/list")
        ]

    def device_info(self, serial: str) -> Device:
        d = self.call("/api/lapp/device/info", deviceSerial=serial).get("data") or {}
        return Device(
            serial=str(d.get("deviceSerial", serial)),
            name=str(d.get("deviceName", "")),
            status=int(d.get("status", 0) or 0),
            is_encrypt=int(d.get("isEncrypt", 0) or 0),
            model=str(d.get("model", "")),
        )

    def device_status(self, serial: str, channel: int = 1) -> DeviceStatus:
        d = self.call("/api/lapp/device/status/get", deviceSerial=serial, channel=channel).get("data") or {}
        return DeviceStatus(
            disk_num=int(d.get("diskNum", 0) or 0),
            disk_state=str(d.get("diskState", "") or ""),
            cloud_status=int(d.get("cloudStatus", -1) if d.get("cloudStatus") is not None else -1),
        )

    def alarm_list(self, serial: str, start_ms: int, end_ms: int) -> list[Alarm]:
        rows = self._paged(
            "/api/lapp/alarm/device/list",
            deviceSerial=serial,
            startTime=start_ms,
            endTime=end_ms,
            alarmType=-1,
            status=2,
        )
        alarms = [
            Alarm(
                alarm_id=str(r.get("alarmId", "")),
                serial=str(r.get("deviceSerial", serial)),
                alarm_type=int(r.get("alarmType", 0) or 0),
                alarm_name=str(r.get("alarmName", "") or ""),
                alarm_time_ms=int(r.get("alarmTime", 0) or 0),
                channel_no=int(r.get("channelNo", 1) or 1),
                is_encrypt=int(r.get("isEncrypt", 0) or 0),
                pic_url=str(r.get("alarmPicUrl", "") or ""),
                raw=r,
            )
            for r in rows
            if r.get("alarmId")
        ]
        alarms.sort(key=lambda a: a.alarm_time_ms)
        return alarms

    def capture(self, serial: str, channel: int = 1) -> str:
        data = self.call("/api/lapp/device/capture", deviceSerial=serial, channelNo=channel).get("data") or {}
        url = str(data.get("picUrl", ""))
        if not url:
            raise EzvizError("capture", "EZVIZ không trả về ảnh", "Thử lại sau.")
        return url

    def encrypt_off(self, serial: str, validate_code: str) -> None:
        register_secret(validate_code)
        self.call("/api/lapp/device/encrypt/off", deviceSerial=serial, validateCode=validate_code)

    def live_address(
        self,
        serial: str,
        channel: int,
        protocol: int,
        source_type: int,
        start: str | None = None,
        stop: str | None = None,
        code: str | None = None,
    ) -> str:
        """URL phát lại: protocol 2 = HLS, 4 = FLV; source_type 2 = thẻ nhớ, 3 = cloud (R7)."""
        data = self.call(
            "/api/lapp/v2/live/address/get",
            deviceSerial=serial,
            channelNo=channel,
            protocol=protocol,
            type=source_type,
            startTime=start,
            stopTime=stop,
            quality=2,
            expireTime=300,
            code=code,
        ).get("data") or {}
        url = str(data.get("url", ""))
        if not url:
            raise EzvizError("live", "EZVIZ không trả về URL phát lại", "")
        return url
