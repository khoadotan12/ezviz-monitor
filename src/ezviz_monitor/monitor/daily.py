"""Việc theo ngày: sinh `README_for_ChatGPT.md` (FR-028). Coverage và tổng kết buổi sáng thuộc US7."""

from __future__ import annotations

import os
from datetime import datetime, tzinfo
from pathlib import Path

from ezviz_monitor.config import Config

README_NAME = "README_for_ChatGPT.md"

TEMPLATE = """\
# Dữ liệu camera — hướng dẫn cho ChatGPT

## Bối cảnh
- Cửa hàng mở cửa {open_start}–{open_end} mỗi ngày (giờ Việt Nam, {tz}).
- Camera đếm khách: **{door_camera}** — {door_description}.
- Camera khác: {other_cameras}.

## Tệp
- `events.jsonl`: mỗi dòng một bản ghi JSON. Với cùng `id`, dùng **dòng cuối cùng**.
  - `type`: `event` (sự kiện camera), `scheduled` (ảnh chụp định kỳ), `video_clip` (clip khi có người),
    `status` (camera online/offline, thẻ nhớ), `coverage` (tóm tắt độ đầy đủ dữ liệu một ngày).
  - `window`: `customer_count` = trong giờ mở cửa; `after_hours` = ngoài giờ.
  - `abnormal: true` = bất thường ngoài giờ: có người hoặc chuyển động khi cửa hàng đóng cửa, camera mất kết nối, thẻ nhớ lỗi hoặc không có thẻ.
  - `timestamp` có múi giờ; `date` dùng để lọc theo ngày.
- `snapshots/<camera>/` và `clips/<camera>/`: tên file là giờ chụp hoặc giờ bắt đầu clip.

## Yêu cầu đếm khách
1. Chỉ dùng dữ liệu có `window = "customer_count"` của camera **{door_camera}** trong ngày được hỏi.
2. Đếm số người **đi vào** quán. **Không** đếm người đi ra, người đi ngang qua ngoài cửa, hay nhân viên (nếu nhận ra).
3. Một người xuất hiện ở nhiều clip hoặc ảnh liên tiếp chỉ tính **một lần**.
4. Mỗi clip có `alarm_ids` là các lần camera phát hiện người. Một clip có thể có nhiều người.
5. Đọc bản ghi `coverage` của ngày đó trước:
   - `gaps` cho biết khoảng thời gian nào thiếu dữ liệu, và lý do.
   - Nếu `clip_fallback_reason` có giá trị, ngày đó không có clip; hãy đếm từ ảnh (`event`, `scheduled`) và nói rõ độ tin cậy thấp hơn.
6. Trả lời: tổng số khách, số khách theo từng giờ, các khoảng thiếu dữ liệu, và những trường hợp không chắc chắn kèm giờ.

## Yêu cầu xem bất thường
- Lọc `abnormal = true`. Mô tả ngắn từng trường hợp (giờ, camera, thấy gì) và đánh giá mức độ đáng lo.
"""


def tz_name(tz: tzinfo | None) -> str:
    key = getattr(tz, "key", None)
    if key:
        return str(key)
    real = os.path.realpath("/etc/localtime")
    if "zoneinfo/" in real:
        return real.split("zoneinfo/", 1)[1]
    return datetime.now(tz).strftime("UTC%z")


def render_readme(config: Config, tz: tzinfo | None) -> str:
    door = config.door_camera
    others = [c.name for c in config.enabled_cameras if not c.door]
    return TEMPLATE.format(
        open_start=f"{config.schedule.open_start:%H:%M}",
        open_end=f"{config.schedule.open_end:%H:%M}",
        tz=tz_name(tz),
        door_camera=door.name if door else "(chưa chọn)",
        door_description=(door.door_description if door and door.door_description else "không có mô tả"),
        other_cameras=", ".join(others) if others else "không có",
    )


def write_readme(config: Config, tz: tzinfo | None) -> Path:
    """Ghi file tạm rồi `os.replace`, để ChatGPT không bao giờ đọc phải file ghi dở."""
    config.data_dir.mkdir(parents=True, exist_ok=True)
    path = config.data_dir / README_NAME
    tmp = path.with_name(README_NAME + ".tmp")
    tmp.write_text(render_readme(config, tz), encoding="utf-8")
    os.replace(tmp, path)
    return path
