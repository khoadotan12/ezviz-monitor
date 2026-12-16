# Tasks: EZVIZ Monitor — app macOS có giao diện

**Input**: [spec.md](spec.md), [plan.md](plan.md), [contracts/ipc.md](contracts/ipc.md)
**Tests**: có — pytest cho backend, `swift test` cho logic app.

## Phase 1: Backend (nền cho mọi story)

- [X] T101 [US4] Job ảnh định kỳ theo camera và Chụp ngay trong `src/ezviz_monitor/monitor/snapshots.py`; đăng ký trong `register_jobs` (`src/ezviz_monitor/app.py`); `[[cameras]].snapshot_seconds` và bảng `[notify]` trong `src/ezviz_monitor/config.py`; thêm `manual` vào enum `source` của cả hai bản schema
- [X] T102 [P] [US4] Test ảnh định kỳ: số ảnh/giờ theo chu kỳ, ngoài giờ không chụp, camera offline/tắt bị bỏ qua, lỗi chụp/tải/hết dung lượng không dừng job, không chụp bù sau khi thức dậy, trùng tên có hậu tố, chụp ngay ghi `source: "manual"` — `tests/integration/test_snapshots.py`
- [X] T103 [US3] Số liệu dashboard dùng chung (`src/ezviz_monitor/status_info.py`); `status --json` theo contracts/ipc.md
- [X] T104 [US1] Lệnh `serve` (`src/ezviz_monitor/serve.py`): JSON Lines, chuyển log thành `activity`, lệnh `capture_now`/`refresh`/`shutdown`, thoát khi EOF stdin hoặc mất tiến trình cha, `fatal` khi khoá bị giữ
- [X] T105 [P] [US1] Test `serve` trong tiến trình với stdin/stdout giả: `hello`/`state`, `capture_now` trả `result`, EOF → `stopped`; test chạy thật bằng subprocess: đóng stdin → tiến trình thoát ≤ 10 giây — `tests/integration/test_serve.py`
- [X] T106 [US6] `settings get/set` (`src/ezviz_monitor/settings_io.py`): giữ chú thích, kiểm tra bằng `parse_config`, token Telegram chỉ ghi `.env`; `test-connection` — test `tests/unit/test_settings_io.py`
- [X] T107 [US2] `migrate-launchagent [--check]` trong `src/ezviz_monitor/launchd.py`: bootout, sao lưu plist, gỡ app phụ cũ có kiểm tra; test với launchctl giả — `tests/unit/test_migrate.py`

## Phase 2: App SwiftUI

- [X] T108 [US1] Swift Package `macos/` + `EZVIZMonitorCore` (giải mã message, mô hình trạng thái, lọc thư viện) + test `swift test`
- [X] T109 [US1] `BackendController`: chạy/dừng/khởi động lại `serve`, đọc JSON Lines, dừng êm có hạn giờ, chống chạy trùng; `OneShot` cho lệnh một lần; tìm Python (bundle → `.venv` của workspace)
- [X] T110 [US1] App lifecycle: cửa sổ chính, ẩn khi đóng, mở lại từ Dock, Cmd+Q chờ backend dừng; Onboarding chọn workspace
- [X] T111 [US3] Dashboard + thẻ camera + xem ảnh lớn; ảnh thu nhỏ tải nền
- [X] T112 [US2] Banner chuyển đổi LaunchAgent
- [X] T113 [US5] Thư viện ảnh: lọc ngày/camera/khoảng giờ, lưới tải lười, xem ảnh gốc, mở trong Finder
- [X] T114 [US6] Settings: các mục theo spec, Login Item (`SMAppService`), Bắt đầu khi mở app, Kiểm tra kết nối
- [X] T115 [US7] Activity: danh sách có mức độ/nhóm/giờ, lọc theo mức độ, Mở thư mục log

## Phase 3: Đóng gói & tài liệu

- [X] T116 `macos/scripts/build_app.sh`: build release, dựng bundle, icon, Python độc lập + backend, ký ad-hoc → `build/EZVIZ Monitor.app`
- [X] T117 `docs/macos-app.md`: build, cài, chuyển đổi LaunchAgent, gỡ lỗi; cập nhật README
- [X] T118 Kiểm tra end-to-end: mở app đã đóng gói, Start/Stop/Restart, Cmd+Q, không sót tiến trình; chạy toàn bộ pytest và `swift test`
