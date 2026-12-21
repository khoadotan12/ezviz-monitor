"""Cập nhật `config.toml` của workspace có sẵn cho bản 005, đúng một lần.

- Giờ mở cửa cũ 06:00–12:00 thành 06:00–13:30 (chỉ khi `open_end` vẫn là giá trị mặc định cũ "12:00").
- Camera H3C chụp mỗi 300 giây (chỉ khi chưa có `snapshot_seconds` riêng). C6N và camera khác giữ nguyên.

Mốc đã chạy nằm trong state DB: người dùng sửa lại sau đó (ví dụ đặt lại 12:00) thì không bị ghi đè.
Sửa theo dòng để giữ chú thích, serial và mọi khoá khác; kiểm tra bằng `parse_config` trước khi ghi.
"""

from __future__ import annotations

import re
import tomllib
from pathlib import Path

from ezviz_monitor.clock import Clock, iso
from ezviz_monitor.store.state import StateDB

MIGRATION_005 = "005-open-end-1330-h3c-300"
OLD_OPEN_END = "12:00"
NEW_OPEN_END = "13:30"
H3C_NAME = "H3C"
H3C_SNAPSHOT_SECONDS = 300

CAMERA_HEADER = re.compile(r"^\s*\[\[\s*cameras\s*\]\]\s*(#.*)?$")
ANY_HEADER = re.compile(r"^\s*\[")


def _set_camera_key(text: str, camera_name: str, key: str, rendered: str) -> str:
    """Thêm `key = value` vào cuối khối `[[cameras]]` có `name = "<camera_name>"` (khối đó chưa có khoá này)."""
    lines = text.splitlines(keepends=True)
    name_re = re.compile(rf'^\s*name\s*=\s*["\']{re.escape(camera_name)}["\']\s*(#.*)?$')
    i = 0
    while i < len(lines):
        if CAMERA_HEADER.match(lines[i]):
            end = next((j for j in range(i + 1, len(lines)) if ANY_HEADER.match(lines[j])), len(lines))
            if any(name_re.match(lines[j].rstrip("\n")) for j in range(i + 1, end)):
                insert = end
                while insert > i + 1 and not lines[insert - 1].strip():
                    insert -= 1
                if insert and not lines[insert - 1].endswith("\n"):
                    lines[insert - 1] += "\n"
                lines.insert(insert, f"{key} = {rendered}\n")
                return "".join(lines)
            i = end
            continue
        i += 1
    return text


def plan_005(text: str) -> tuple[str, list[str]]:
    """Trả về (nội dung mới, các thay đổi). Không đổi gì thì trả lại nguyên văn."""
    from ezviz_monitor.settings_io import set_toml_key

    raw = tomllib.loads(text)
    changes: list[str] = []
    schedule = raw.get("schedule") if isinstance(raw.get("schedule"), dict) else {}
    if schedule.get("open_end") == OLD_OPEN_END:
        text = set_toml_key(text, "schedule", "open_end", NEW_OPEN_END)
        changes.append(f"schedule.open_end {OLD_OPEN_END} → {NEW_OPEN_END}")
    for cam in raw.get("cameras") or []:
        if isinstance(cam, dict) and cam.get("name") == H3C_NAME and "snapshot_seconds" not in cam:
            updated = _set_camera_key(text, H3C_NAME, "snapshot_seconds", str(H3C_SNAPSHOT_SECONDS))
            if updated != text:
                text = updated
                changes.append(f"{H3C_NAME}.snapshot_seconds = {H3C_SNAPSHOT_SECONDS}")
    return text, changes


def migrate_workspace(project: Path, state: StateDB, clock: Clock, dry_run: bool = False) -> list[str]:
    """Chạy migration 005 nếu chưa chạy. Trả về các thay đổi (rỗng nếu không cần đổi hoặc đã chạy)."""
    from ezviz_monitor.settings_io import _write_atomic, validate_text

    if state.migration_applied(MIGRATION_005):
        return []
    path = project / "config.toml"
    if not path.exists():
        return []
    before = path.read_text(encoding="utf-8")
    after, changes = plan_005(before)
    if dry_run:
        return changes
    if after != before:
        validate_text(after, project)  # sai thì ném lỗi, không ghi gì
        _write_atomic(path, after)
    state.mark_migration(MIGRATION_005, iso(clock.now()))
    return changes
