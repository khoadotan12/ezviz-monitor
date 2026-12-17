# Tasks: Phân tích hôm nay bằng Codex

**Input**: [spec.md](spec.md), [plan.md](plan.md)

## Phase 1: Lõi (EZVIZMonitorCore)

- [X] T401 [P] Test với CLI giả: sinh lời nhắn, ngày và múi giờ Asia/Ho_Chi_Minh, đường dẫn có dấu cách và tiếng Việt, tìm CLI, thiếu cấu hình, gửi thành công, gửi lỗi, cảnh báo resume, chặn bấm trùng (SC-402), trong `macos/Tests/EZVIZMonitorCoreTests/CodexTests.swift`
- [X] T402 CodexSettings, CodexSettingsStore (UserDefaults, không có Thread ID mặc định) (FR-408), trong `macos/Sources/EZVIZMonitorCore/Codex.swift`
- [X] T403 CodexLocator: đường dẫn tự đặt, các vị trí cài phổ biến, `PATH` (FR-403), trong `macos/Sources/EZVIZMonitorCore/Codex.swift`
- [X] T404 CodexPrompt và ngày phân tích theo Asia/Ho_Chi_Minh (FR-404, FR-409), trong `macos/Sources/EZVIZMonitorCore/Codex.swift`
- [X] T405 CommandRunning + ProcessCommandRunner: `Process` với đối số riêng, đọc stdout/stderr, thời gian chờ (FR-402), trong `macos/Sources/EZVIZMonitorCore/Codex.swift`
- [X] T406 Kiểm tra trước khi gửi: CLI, `queue`, đăng nhập, thread, thư mục dữ liệu, dữ liệu hôm nay (FR-405), trong `macos/Sources/EZVIZMonitorCore/Codex.swift`
- [X] T407 Gửi `codex queue --thread --message --resume`, phân loại 3 kết quả, làm sạch lỗi (FR-406, FR-407, FR-410), trong `macos/Sources/EZVIZMonitorCore/Codex.swift`

## Phase 2: App

- [X] T408 AppModel: `analyzeToday()` chạy ngoài main thread, chặn bấm trùng, ghi Hoạt động, hiện kết quả (FR-401, FR-410, FR-411), trong `macos/Sources/EZVIZMonitor/AppModel.swift`
- [X] T409 Nút "Phân tích hôm nay" trên thanh công cụ (FR-401), trong `macos/Sources/EZVIZMonitor/Views/ContentView.swift`
- [X] T410 Tab Codex trong Settings với Kiểm tra kết nối không gửi tin (FR-408), trong `macos/Sources/EZVIZMonitor/Views/SettingsView.swift`

## Phase 3: Hoàn thiện

- [X] T411 Tài liệu: mục Codex trong `docs/macos-app.md` và `README.md`
- [X] T412 Chạy `swift test` và `uv run --system-certs pytest`; đóng gói, cài lại app, đặt Thread ID của người dùng vào UserDefaults trên máy (không commit)
- [ ] T413 ⚠️ Cần người dùng: bấm "Phân tích hôm nay" và xem yêu cầu cùng câu trả lời trong thread Codex
