# Implementation Plan: Phân tích hôm nay bằng Codex

**Branch**: `feat/004-codex-analysis` | **Spec**: [spec.md](spec.md)

## Technical Context

- Swift 5.10, SwiftUI, macOS 14 — cùng package `macos/` của feature 002.
- Không thêm thư viện. Không đụng backend Python (`src/ezviz_monitor`).
- Codex CLI 0.178 (`codex queue`, `codex login status`), gọi qua `Foundation.Process`.

## Cấu trúc

```
macos/Sources/EZVIZMonitorCore/Codex.swift          # CodexIntegrationService và các phần thuần (test được)
macos/Sources/EZVIZMonitor/AppModel.swift           # codexInFlight, analyzeToday(), ghi Hoạt động
macos/Sources/EZVIZMonitor/Views/ContentView.swift  # nút trên thanh công cụ
macos/Sources/EZVIZMonitor/Views/SettingsView.swift # tab Codex
macos/Tests/EZVIZMonitorCoreTests/CodexTests.swift  # test với CLI giả (script tạm)
```

## Thiết kế

- **CodexSettings / CodexSettingsStore**: `enabled`, `executablePath`, `threadID` trong UserDefaults (`codexEnabled`, `codexExecutablePath`, `codexThreadID`). Không có giá trị mặc định cho Thread ID.
- **CodexLocator**: danh sách vị trí cài phổ biến + `PATH`; đường dẫn tự đặt được ưu tiên và mở rộng `~`.
- **CodexPrompt**: ngày `DD/MM/YYYY` theo `Asia/Ho_Chi_Minh`, đường dẫn thư mục dữ liệu nguyên văn (có thể có dấu cách, tiếng Việt).
- **CommandRunning**: giao thức chạy lệnh; bản thật dùng `Process` với `executableURL` + `arguments`, đọc stdout/stderr bất đồng bộ, có thời gian chờ và kết thúc tiến trình khi quá hạn. Test dùng script giả.
- **Kiểm tra trước khi gửi** (`preflight`): bật → tìm CLI → `queue --help` có `--thread` → `login status` có "Logged in" và không có "Not logged in" → Thread ID: UUID có file `rollout-*-<id>.jsonl` trong `sessions/` hoặc dòng `id`/`thread_name` khớp trong `session_index.jsonl`; nằm trong `archived_sessions/` thì báo đã lưu trữ → thư mục dữ liệu tồn tại → có dữ liệu hôm nay (`events.jsonl` có `"date": "YYYY-MM-DD"`, hoặc file trong `snapshots/*/YYYY-MM-DD_*`, `clips/*/YYYY-MM-DD_*`, `playback/*/YYYY-MM-DD/`).
- **Phân loại kết quả** (`CodexQueueResult.parse`): mã ≠ 0 hoặc có `failed to queue` → lỗi; có `could not resume` hoặc `Warning:` nhắc tới resume → đã xếp hàng nhưng chưa resume; còn lại (thường là `Queued message … for thread …`) → đã xếp hàng.
- **SubmissionGate**: cờ đang gửi trên MainActor; lần bấm khi đang gửi trả về ngay, không chạy lệnh.
- **Làm sạch lỗi**: bỏ mã ANSI, che `Bearer …`, `token=…`, `sk-…`, rút gọn còn 300 ký tự.

## Bảo mật

- Lời nhắn chỉ gồm văn bản cố định, ngày và đường dẫn thư mục dữ liệu.
- Thread ID của người dùng chỉ ghi vào UserDefaults trên máy họ (`defaults write com.local.ezviz-monitor.app codexThreadID …`), không có trong code, test hay tài liệu commit.
- Không đọc nội dung thread Codex; chỉ xem tên file và `id`/`thread_name` trong `session_index.jsonl` để xác nhận thread tồn tại.
