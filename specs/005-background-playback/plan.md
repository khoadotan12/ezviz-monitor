# Implementation Plan: 005 Tự tải video thẻ nhớ nền

**Branch**: `feat/005-background-playback` | **Spec**: [spec.md](spec.md)

## Kiến trúc

- **Backend (Python, tiến trình `serve` do app quản lý)**
  - `monitor/auto_playback.py`: `AutoPlayback` — điều phối duy nhất. Tick 5 giây: thu kết quả → hết hạn → đối chiếu khung đã qua (tạo một *lượt*/batch) → giao việc (≤2 worker, ≤1 việc/camera) → đóng lượt và gửi một tin. Tiến độ lưu ở SQLite (`playback_job`, `playback_batch`). `SdRunner` gọi `playback.run_window`.
  - `playback.py`: `GlobalSlots` (khoá file, 8 luồng chung cho tải tay và tự tải), `run_window`, `saved_parts` nhận cả file tải tay khác ranh giới.
  - `monitor/media_retention.py`: dọn `snapshots/` và `playback/` đúng ngày N-4 theo tên file, mỗi ngày một lần; bỏ qua symlink, file tạm, file lạ, thư mục đang tải, file vừa ghi.
  - `migrations.py`: migration `005-open-end-1330-h3c-300`, chạy một lần (mốc trong state DB), sửa theo dòng để giữ chú thích/serial.
  - `monitor/snapshots.py`: `next_due` từ lượt chụp gần nhất (cả chụp tay), gập về giờ mở cửa kế tiếp.
  - `monitor/modes.py` `is_detection`, `monitor/alarms.py`, `monitor/daily.py`: không gửi tin phát hiện người / tổng kết; `dispatcher.purge_legacy_detection`.
  - `status_info.build_state`: thêm `auto_playback` từng camera, `media_retention_days`; `serve` gửi `playback_saved`.
- **App (SwiftUI)**: `AutoPlaybackStatus` trong state; thẻ camera có `AutoPlaybackRow`; Settings có công tắc tự tải từng camera và số giờ giữ media; màn Video thẻ nhớ làm mới khi nhận `playback_saved`; gỡ toàn bộ tích hợp Codex (004); `SmokeHarness` + `macos/scripts/smoke_app.sh`.

## Quyết định

- Lượt (batch) được tạo cho mỗi lần đối chiếu: một khung vừa xong trong 15 phút là `live`, còn lại là `catchup`; một tin khi mọi việc của lượt kết thúc.
- Lỗi tạm thời không lưu được gì → hoãn 10 phút, tối đa 6 lần, rồi ghi thất bại cả khung.
- Hạn giữ media dùng tên file (giờ ghi hình), không dùng mtime; bỏ qua file sửa trong 15 phút gần nhất.
- Không tự kích hoạt lại LaunchAgent cũ; app vẫn là chủ duy nhất.

## Chẩn đoán màn hình trống (§1)

Không tái hiện được màn hình trống trong bản đóng gói với Codex CLI giả (queued, resume_failed, fail): ảnh cửa sổ trước/trong/sau khi gửi đều đủ nội dung, main thread đứng tối đa ~150 ms. Sau đó người dùng quyết định gỡ hẳn tính năng, nên mục này khép lại cùng việc gỡ.
