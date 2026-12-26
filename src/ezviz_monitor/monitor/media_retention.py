"""Dọn ảnh và video thẻ nhớ đã tải theo ngày: hôm nay là N thì tới lượt ngày N-4 trở về trước (005 §4, 008).

Các ngày mới hơn giữ nguyên. Hỏi người dùng rồi mới xoá: xem monitor/daily_cleanup.py.

Chỉ đụng tới hai thư mục do app quản lý trong thư mục dữ liệu:
- `snapshots/<camera>/<YYYY-MM-DD_HH-MM-SS>[_N].jpg`: ngày lấy từ tên file (giờ VN).
- `playback/<camera>/<YYYY-MM-DD>/<camera>_<YYYYMMDD>_<HHMMSS>-<HHMMSS>[_partial|_sample].mp4`: ngày ghi
  lấy từ tên file.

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
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Callable, Iterable

log = logging.getLogger("ezviz_monitor.retention")

ROOTS = ("snapshots", "playback")
RECENT_WRITE = timedelta(minutes=15)
SNAPSHOT_RE = re.compile(r"^(\d{4}-\d{2}-\d{2})_(\d{2})-(\d{2})-(\d{2})(?:_\d+)?\.(?:jpe?g|png)$", re.I)
PLAYBACK_RE = re.compile(r"^[A-Za-z0-9_-]+?_(\d{8})_(\d{6})-(\d{6})(?:_(?:partial|sample))?\.mp4$")


@dataclass
class MediaCleanup:
    days: list[date]  # ngày tới lượt dọn
    days_found: list[date] = field(default_factory=list)  # ngày trong `days` có file để xoá
    files: list[Path] = field(default_factory=list)
    skipped: list[tuple[Path, str]] = field(default_factory=list)
    folders: list[Path] = field(default_factory=list)
    bytes: int = 0


def target_day(today: date, days: int) -> date:
    """Ngày mới nhất tới lượt dọn khi hôm nay là `today`; ngày cũ hơn cũng tới lượt."""
    return today - timedelta(days=days)


def media_day(root: str, name: str) -> date | None:
    """Ngày của file; None nếu tên không đúng mẫu do app tạo."""
    m = (SNAPSHOT_RE if root == "snapshots" else PLAYBACK_RE).match(name)
    if not m:
        return None
    try:
        if root == "snapshots":
            return datetime.strptime("".join(m.groups()), "%Y-%m-%d%H%M%S").date()
        datetime.strptime(m.group(3), "%H%M%S")
        return datetime.strptime(m.group(1) + m.group(2), "%Y%m%d%H%M%S").date()
    except ValueError:
        return None


def _inside(path: Path, root: Path) -> bool:
    try:
        path.resolve().relative_to(root.resolve())
        return True
    except (OSError, ValueError):
        return False


def days_with_files(data_dir: Path) -> set[date]:
    """Các ngày còn ảnh hoặc video, kể cả file đang bận."""
    found: set[date] = set()
    for name in ROOTS:
        for _current, dirs, files in os.walk(data_dir / name):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            found |= {d for d in (media_day(name, f) for f in files) if d is not None}
    return found


def scan(data_dir: Path, days: Iterable[date], busy: Callable[[Path], bool] | None = None,
         roots: tuple[str, ...] = ROOTS, saved_before: float | None = None) -> MediaCleanup:
    """Liệt kê file của đúng các ngày `days` (không xoá).

    `saved_before` (giờ epoch): chỉ lấy file lưu trước lúc đó, thay cho luật bỏ qua file vừa ghi trong 15 phút.
    """
    result = MediaCleanup(days=sorted(set(days)))
    found: set[date] = set()
    wall = time.time()
    for name in roots:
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
                day = media_day(name, fname)
                if day is None:
                    result.skipped.append((path, "tên lạ"))
                    continue
                if day not in result.days:
                    continue
                try:
                    st = path.lstat()
                except OSError:
                    continue
                if path.is_symlink() or not path.is_file() or not _inside(path, root):
                    result.skipped.append((path, "symlink hoặc ngoài thư mục"))
                    continue
                if saved_before is not None:
                    if st.st_mtime > saved_before:
                        continue
                elif wall - st.st_mtime < RECENT_WRITE.total_seconds():
                    result.skipped.append((path, "vừa ghi"))
                    continue
                result.files.append(path)
                result.bytes += st.st_size
                found.add(day)
    result.files.sort()
    result.days_found = sorted(found)
    return result


def cleanup_media(data_dir: Path, days: Iterable[date], dry_run: bool = False,
                  busy: Callable[[Path], bool] | None = None, only: set[Path] | None = None,
                  roots: tuple[str, ...] = ROOTS, saved_before: float | None = None) -> MediaCleanup:
    """Xoá file của các ngày `days`; có `only` thì chỉ xoá file nằm trong danh sách đó."""
    result = scan(data_dir, days, busy, roots, saved_before)
    if only is not None:
        result.files = [p for p in result.files if p in only]
    if dry_run:
        return result
    for path in result.files:
        try:
            path.unlink()
        except FileNotFoundError:
            pass
        except OSError as exc:
            log.warning("Không xoá được %s: %s", path.name, exc)
    for name in roots:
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
    if result.files and saved_before is None:
        log.info("Dọn ảnh và video ngày %s: xoá %d file (%.1f MB)", ", ".join(map(str, result.days_found)),
                 len(result.files),
                 result.bytes / 1024**2)
    return result
