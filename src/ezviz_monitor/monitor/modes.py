"""Chế độ theo giờ (R12, FR-025, FR-039): tính theo giờ xảy ra sự kiện, không theo giờ xử lý."""

from __future__ import annotations

from datetime import date, datetime, timedelta, tzinfo
from typing import Callable

from ezviz_monitor.config import Config

CUSTOMER_COUNT = "customer_count"
AFTER_HOURS = "after_hours"

# Báo động phát hiện người/chuyển động (005 §5): vẫn lưu như cũ nhưng không gửi thông báo.
# Mã đã biết của EZVIZ: 10000 cảm biến thân nhiệt (PIR), 10002 chuyển động, 10013 vượt đường kẻ, 10014 xâm nhập vùng.
DETECTION_TYPES = frozenset({10000, 10002, 10013, 10014})
DETECTION_WORDS = ("motion", "human", "person", "people", "body", "pir", "intrusion", "line crossing",
                   "người", "chuyển động", "di chuyển", "xâm nhập", "vượt đường")


def never_closed(_day: date) -> bool:
    return False


class Modes:
    def __init__(self, config: Config, is_closed: Callable[[date], bool] = never_closed) -> None:
        self.config = config
        self.schedule = config.schedule
        self.is_closed = is_closed  # ngày quán nghỉ (010): cả ngày tính là ngoài giờ

    def window_for(self, when: datetime) -> str:
        t = when.timetz().replace(tzinfo=None)
        if self.schedule.open_start <= t < self.schedule.open_end and not self.is_closed(when.date()):
            return CUSTOMER_COUNT
        return AFTER_HOURS

    def is_abnormal(self, alarm_type: int, when: datetime) -> bool:
        if self.window_for(when) != AFTER_HOURS:
            return False
        types = self.config.abnormal.alarm_types
        return types == "all" or alarm_type in types

    def is_detection(self, alarm_type: int | None, alarm_name: str = "") -> bool:
        """Báo động phát hiện người/chuyển động. Không coi mọi loại là "người" khi `person_alarm_types = "all"`:
        chỉ mã đã biết, mã người dùng khai báo riêng, hoặc tên báo động có từ khoá phát hiện."""
        if alarm_type in DETECTION_TYPES:
            return True
        types = self.config.customer.person_alarm_types
        if types != "all" and alarm_type in types:
            return True
        name = (alarm_name or "").lower()
        return any(word in name for word in DETECTION_WORDS)

    def is_person(self, alarm_type: int) -> bool:
        types = self.config.customer.person_alarm_types
        return types == "all" or alarm_type in types

    def open_bounds(self, day: date, tz: tzinfo) -> tuple[datetime, datetime]:
        start = datetime.combine(day, self.schedule.open_start, tzinfo=tz)
        end = datetime.combine(day, self.schedule.open_end, tzinfo=tz)
        return start, end

    def daily_job_due(self, day: date, now: datetime) -> bool:
        """Đã qua `open_end` + `daily_job_delay_minutes` của ngày `day` chưa."""
        _, end = self.open_bounds(day, now.tzinfo)  # type: ignore[arg-type]
        return now >= end + timedelta(minutes=self.schedule.daily_job_delay_minutes)
