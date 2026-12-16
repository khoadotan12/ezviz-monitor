"""Dọn dữ liệu quá `retention_days` (FR-020): bỏ dòng quá hạn trước, xoá file sau."""

from __future__ import annotations

import logging
import re
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path

from ezviz_monitor.clock import date_str
from ezviz_monitor.store.events_log import EventsLog

log = logging.getLogger(__name__)

STAMP = re.compile(r"^(\d{4}-\d{2}-\d{2})_\d{2}-\d{2}-\d{2}")
MEDIA_DIRS = ("snapshots", "clips")


@dataclass
class CleanupResult:
    cutoff: str
    lines_removed: int = 0
    files: list[Path] = field(default_factory=list)


def cutoff_date(now: datetime, retention_days: int) -> str:
    """Giữ dữ liệu của `retention_days` ngày gần nhất, tính cả hôm nay."""
    return date_str(now - timedelta(days=retention_days - 1))


def expired_files(data_dir: Path, cutoff: str) -> list[Path]:
    files = []
    for folder in MEDIA_DIRS:
        root = data_dir / folder
        if not root.exists():
            continue
        for path in root.rglob("*"):
            match = STAMP.match(path.name)
            if path.is_file() and match and match.group(1) < cutoff:
                files.append(path)
    return sorted(files)


def cleanup(events: EventsLog, data_dir: Path, now: datetime, retention_days: int,
            dry_run: bool = False) -> CleanupResult:
    cutoff = cutoff_date(now, retention_days)
    result = CleanupResult(cutoff=cutoff)

    def keep(record: dict) -> bool:
        return str(record.get("date", "9999-99-99")) >= cutoff

    if dry_run:
        result.lines_removed = sum(1 for r in _all_lines(events) if not keep(r))
        result.files = expired_files(data_dir, cutoff)
        return result
    # Bỏ dòng trước, xoá file sau: không bao giờ có dòng trỏ tới file đã xoá.
    result.lines_removed = events.rewrite(keep)
    result.files = expired_files(data_dir, cutoff)
    for path in result.files:
        path.unlink(missing_ok=True)
    for folder in MEDIA_DIRS:
        root = data_dir / folder
        if root.exists():
            for sub in sorted(root.iterdir()):
                if sub.is_dir() and not any(sub.iterdir()):
                    sub.rmdir()
    if result.lines_removed or result.files:
        log.info("Dọn dữ liệu trước %s: %d dòng, %d file", cutoff, result.lines_removed, len(result.files))
    return result


def _all_lines(events: EventsLog) -> list[dict]:
    return [record for _, record in events._iter_file() if isinstance(record, dict)]
