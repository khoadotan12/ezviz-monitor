"""Chế độ theo giờ (R12, FR-025, FR-039): tính theo giờ xảy ra sự kiện, không theo giờ xử lý."""

from __future__ import annotations

from datetime import date, datetime, timedelta, tzinfo

from ezviz_monitor.config import Config

CUSTOMER_COUNT = "customer_count"
AFTER_HOURS = "after_hours"


class Modes:
    def __init__(self, config: Config) -> None:
        self.config = config
        self.schedule = config.schedule

    def window_for(self, when: datetime) -> str:
        t = when.timetz().replace(tzinfo=None)
        if self.schedule.open_start <= t < self.schedule.open_end:
            return CUSTOMER_COUNT
        return AFTER_HOURS

    def is_abnormal(self, alarm_type: int, when: datetime) -> bool:
        if self.window_for(when) != AFTER_HOURS:
            return False
        types = self.config.abnormal.alarm_types
        return types == "all" or alarm_type in types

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
