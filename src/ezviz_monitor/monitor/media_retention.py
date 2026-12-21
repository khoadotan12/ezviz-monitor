"""Giữ ảnh và video thẻ nhớ đã tải trong 72 giờ gần nhất (005 §4).

Chỉ đụng tới hai thư mục do app quản lý trong thư mục dữ liệu:
- `snapshots/<camera>/<YYYY-MM-DD_HH-MM-SS>[_N].jpg`: tuổi tính theo giờ chụp (tên file, giờ VN).
- `playback/<camera>/<YYYY-MM-DD>/<camera>_<YYYYMMDD>_<HHMMSS>-<HHMMSS>[_partial|_sample].mp4`: tuổi tính theo
  giờ kết thúc đoạn ghi.

Bỏ qua: file đang ghi (`.part`, `.tmp`, thư mục `.download-*`), file vừa sửa trong 15 phút, thư mục đang có lượt tải,
tên lạ, symlink và mọi thứ ngoài hai thư mục trên. Không bao giờ xoá gì trên thẻ nhớ camera.
Lịch sử sự kiện (`events.jsonl`) và clip vẫn theo `retention_days` như cũ (monitor/retention.py).
"""

from __future__ import annotations

import logging
import os
import re
import time
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Callable
from zoneinfo import ZoneInfo

log = logging.getLogger("ezviz_monitor.retention")

ZONE = ZoneInfo("Asia/Ho_Chi_Minh")
ROOTS = ("snapshots", "playback")
RECENT_WRITE = timedelta(minutes=15)
SNAPSHOT_RE = re.compile(r"^(\d{4}-\d{2}-\d{2})_(\d{2})-(\d{2})-(\d{2})(?:_\d+)?\.(?:jpe?g|png)$", re.I)
PLAYBACK_RE = re.compile(r"^[A-Za-z0-9_-]+?_(\d{8})_(\d{6})-(\d{6})(?:_(?:partial|sample))?\.mp4$")


@dataclass
class MediaCleanup:
    cutoff: datetime
    files: list[Path] = field(default_factory=list)
    skipped: list[tuple[Path, str]] = field(default_factory=list)
    folders: list[Path] = field(default_factory=list)
    bytes: int = 0


def media_time(root: str, name: str) -> datetime | None:
    """Giờ dùng để tính tuổi file; None nếu tên không đúng mẫu do app tạo."""
    try:
        if root == "snapshots":
            m = SNAPSHOT_RE.match(name)
            if not m:
                return None
            return datetime.strptime(f"{m.group(1)} {m.group(2)}{m.group(3)}{m.group(4)}",
                                     "%Y-%m-%d %H%M%S").replace(tzinfo=ZONE)
        m = PLAYBACK_RE.match(name)
        if not m:
            return None
        start = datetime.strptime(f"{m.group(1)} {m.group(2)}", "%Y%m%d %H%M%S")
        end = datetime.strptime(f"{m.group(1)} {m.group(3)}", "%Y%m%d %H%M%S")
        if end < start:
            end += timedelta(days=1)
        return end.replace(tzinfo=ZONE)
    except ValueError:
        return None


def _inside(path: Path, root: Path) -> bool:
    try:
        path.resolve().relative_to(root.resolve())
        return True
    except (OSError, ValueError):
        return False


def scan(data_dir: Path, now: datetime, hours: int,
         busy: Callable[[Path], bool] | None = None) -> MediaCleanup:
    """Liệt kê file quá hạn (không xoá)."""
    result = MediaCleanup(cutoff=now - timedelta(hours=hours))
    wall = time.time()
    for name in ROOTS:
        root = data_dir / name
        if root.is_symlink() or not root.is_dir():
            continue
        for current, dirs, files in os.walk(root, followlinks=False):
            folder = Path(current)
            # Không đi vào thư mục ẩn (thư mục tạm .download-*) hay symlink.
            dirs[:] = [d for d in dirs if not d.startswith(".") and not (folder / d).is_symlink()]
            if busy and busy(folder):
                if files:
                    result.skipped.append((folder, "đang tải"))
                continue
            for fname in files:
                path = folder / fname
                if fname.startswith(".") or fname.endswith((".part", ".tmp")):
                    continue
                when = media_time(name, fname)
                if when is None:
                    result.skipped.append((path, "tên lạ"))
                    continue
                if when >= result.cutoff:
                    continue
                try:
                    st = path.lstat()
                except OSError:
                    continue
                if path.is_symlink() or not path.is_file() or not _inside(path, root):
                    result.skipped.append((path, "symlink hoặc ngoài thư mục"))
                    continue
                if wall - st.st_mtime < RECENT_WRITE.total_seconds():
                    result.skipped.append((path, "vừa ghi"))
                    continue
                result.files.append(path)
                result.bytes += st.st_size
    result.files.sort()
    return result


def cleanup_media(data_dir: Path, now: datetime, hours: int, dry_run: bool = False,
                  busy: Callable[[Path], bool] | None = None) -> MediaCleanup:
    result = scan(data_dir, now, hours, busy)
    if dry_run:
        return result
    for path in result.files:
        try:
            path.unlink()
        except FileNotFoundError:
            pass
        except OSError as exc:
            log.warning("Không xoá được %s: %s", path.name, exc)
    for name in ROOTS:
        root = data_dir / name
        if root.is_symlink() or not root.is_dir():
            continue
        # Xoá thư mục rỗng từ dưới lên; giữ thư mục gốc và thư mục camera.
        for current, _dirs, _files in os.walk(root, topdown=False, followlinks=False):
            folder = Path(current)
            if folder == root or folder.parent == root or folder.is_symlink():
                continue
            if any(part.startswith(".") for part in folder.relative_to(root).parts):
                continue
            if busy and busy(folder):
                continue
            try:
                folder.rmdir()  # chỉ thành công khi rỗng
                result.folders.append(folder)
            except OSError:
                pass
    if result.files:
        log.info("Dọn ảnh và video quá %d giờ: xoá %d file (%.1f MB)", hours, len(result.files),
                 result.bytes / 1024**2)
    return result
