"""Đồng hồ truyền vào được (để test) và các hàm đổi định dạng thời gian."""

from __future__ import annotations

from datetime import date, datetime, timedelta, tzinfo
from zoneinfo import ZoneInfo


class Clock:
    """Giao diện đồng hồ: `now()` luôn trả datetime có múi giờ địa phương."""

    tz: tzinfo

    def now(self) -> datetime:  # pragma: no cover - interface
        raise NotImplementedError

    def now_ms(self) -> int:
        return dt_to_ms(self.now())


SHOP_TZ = "Asia/Ho_Chi_Minh"


class SystemClock(Clock):
    """Giờ thật, luôn theo giờ Việt Nam (005): lịch chụp, khung tải video và tên file không đổi theo múi giờ của Mac."""

    def __init__(self, tz: str = SHOP_TZ) -> None:
        self.tz = ZoneInfo(tz)

    def now(self) -> datetime:
        return datetime.now(self.tz)


class FakeClock(Clock):
    """Đồng hồ giả cho test: đặt giờ và tua tới được."""

    def __init__(self, start: datetime | str = "2026-12-15T10:00:00", tz: str = "Asia/Ho_Chi_Minh") -> None:
        self.tz = ZoneInfo(tz)
        self._now = self._coerce(start)

    def _coerce(self, value: datetime | str) -> datetime:
        if isinstance(value, str):
            value = datetime.fromisoformat(value)
        if value.tzinfo is None:
            value = value.replace(tzinfo=self.tz)
        return value

    def now(self) -> datetime:
        return self._now

    def set(self, value: datetime | str) -> None:
        self._now = self._coerce(value)

    def advance(self, seconds: float = 0, **kwargs: float) -> None:
        self._now = self._now + timedelta(seconds=seconds, **kwargs)


def dt_to_ms(dt: datetime) -> int:
    return int(dt.timestamp() * 1000)


def ms_to_dt(ms: int, tz: tzinfo) -> datetime:
    return datetime.fromtimestamp(ms / 1000, tz=tz)


def iso(dt: datetime) -> str:
    """ISO 8601 có offset, không có phần lẻ của giây: 2026-12-15T22:31:05+07:00."""
    return dt.replace(microsecond=0).isoformat()


def parse_iso(value: str) -> datetime:
    return datetime.fromisoformat(value)


def date_str(dt: datetime | date) -> str:
    return dt.strftime("%Y-%m-%d")


def file_stamp(dt: datetime) -> str:
    """Tên file media: YYYY-MM-DD_HH-MM-SS."""
    return dt.strftime("%Y-%m-%d_%H-%M-%S")


def hm(dt: datetime) -> str:
    return dt.strftime("%H:%M")


def hms(dt: datetime) -> str:
    return dt.strftime("%H:%M:%S")


def dmy(dt: datetime) -> str:
    return dt.strftime("%d/%m/%Y")
