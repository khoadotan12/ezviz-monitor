# Implementation Plan: EZVIZ Monitor — app macOS có giao diện

**Branch**: `feat/002-macos-app` | **Date**: 2026-12-16 | **Spec**: [spec.md](spec.md)

## Summary

Thêm một app SwiftUI mỏng làm giao diện, còn mọi việc giám sát vẫn do backend Python của feature 001 đảm nhận. App chạy backend như tiến trình con (`python -m ezviz_monitor serve`) và trao đổi bằng JSON Lines qua stdin/stdout. Backend được bổ sung job ảnh định kỳ (US4 của 001), lệnh `serve`, các lệnh JSON một lần cho Settings và lệnh chuyển đổi LaunchAgent. Gói `.app` mang theo Python 3.11 độc lập cùng thư viện.

## Technical Context

**Language/Version**: Swift 6 (SwiftUI, macOS 14+) cho app; Python 3.11 cho backend (giữ nguyên).
**Primary Dependencies**: SwiftUI, AppKit (NSWorkspace, NSOpenPanel), ServiceManagement (`SMAppService.mainApp`), ImageIO (ảnh thu nhỏ). Backend: httpx, python-dotenv, tomli-w (không thêm).
**Storage**: không đổi — `data/` (events.jsonl + ảnh), `config.toml`, `.env`, SQLite trạng thái. App chỉ lưu đường dẫn workspace và 2 tuỳ chọn trong UserDefaults.
**Testing**: pytest (backend, như 001); `swift test` cho phần logic của app (giải mã JSON, bộ lọc thư viện, tiện ích thời gian).
**Target Platform**: macOS 14+ Apple Silicon. Không sandbox, ký ad-hoc.
**Project Type**: desktop app + backend có sẵn.
**Performance Goals**: UI không khựng > 100 ms; dashboard cập nhật ≤ 10 giây.
**Constraints**: không ghép chuỗi lệnh shell; không secret trong tham số dòng lệnh, UI, log; không đường dẫn cứng.

## Constitution Check

Constitution của dự án vẫn là template trống → không có cổng nào. Tuân thủ các ràng buộc bảo mật của feature 001.

## Kiến trúc

```
EZVIZ Monitor.app (SwiftUI)
 ├─ BackendController ── Process(python -m ezviz_monitor serve) ── stdin: lệnh JSON
 │                                                              └─ stdout: hello/state/activity/result
 ├─ OneShot runner ──── Process(python -m ezviz_monitor <lệnh> --json)  (Settings, status, test, migrate)
 └─ Đọc thẳng data/ ─── thư viện ảnh, ảnh thu nhỏ (ImageIO, tải nền)
```

### Quyết định

| # | Quyết định | Lý do | Phương án khác |
|---|-----------|-------|----------------|
| D1 | Swift Package (`macos/`) + script đóng gói, không dùng `.xcodeproj` | Build lặp lại được từ dòng lệnh, diff đọc được | Xcode project: khó review, khó tạo bằng tay |
| D2 | JSON Lines qua stdin/stdout | Đơn giản, không mở cổng mạng, EOF báo app mất → không sót tiến trình | Unix socket/XPC: phức tạp hơn, vẫn phải xử lý vòng đời |
| D3 | Lệnh một lần cho Settings/status, `serve` cho giám sát | Settings dùng được cả khi đang dừng; kiểm tra cấu hình bằng đúng `parse_config` của Python | Viết lại kiểm tra bằng Swift: lệch quy tắc |
| D4 | Secret chỉ đi qua stdin của `settings set` | Tham số dòng lệnh lộ qua `ps` | — |
| D5 | Đóng gói Python 3.11 độc lập do uv quản lý (python-build-standalone, đã có trên máy) vào `Contents/Resources/backend/python`, cài backend + thư viện vào đó | Chạy độc lập, không cần uv/venv; không tải thêm runtime | PyInstaller: thêm phụ thuộc, khó gỡ lỗi |
| D6 | Workspace = thư mục chứa `config.toml`/`.env`, người dùng chọn bằng NSOpenPanel lần đầu, lưu trong UserDefaults | Dùng lại cấu hình có sẵn, không ghi cứng đường dẫn | Chuyển cấu hình vào Application Support: phải di chuyển secret |
| D7 | Chuyển đổi LaunchAgent: `launchctl bootout`, chuyển plist sang `~/Library/Application Support/ezviz-monitor/migrated/`, gỡ app phụ chỉ khi nó đúng là app phụ do tool tạo (`CFBundleExecutable = ezviz-monitor`, chỉ mở thư mục) | Plist không còn trong `LaunchAgents` nên không thể tự nạp lại; có bản sao lưu để khôi phục | Chỉ `unload`: plist vẫn nạp lại khi đăng nhập |
| D8 | Bundle id mới `com.local.ezviz-monitor.app` | Tách khỏi nhãn LaunchAgent/app phụ cũ (`com.local.ezviz-monitor`) | Dùng lại id: LaunchServices nhầm với app phụ |
| D9 | Chu kỳ chụp theo camera: `[[cameras]].snapshot_seconds` (tuỳ chọn); mặc định theo `schedule.*` của 001 | Không phá cấu hình cũ | Đổi tên trường: phá cấu hình người dùng |
| D10 | Chụp ngay ghi `type: "scheduled"`, `source: "manual"` (thêm vào enum `source`) | ChatGPT xử lý như ảnh định kỳ; vẫn phân biệt được | Loại mới: phải sửa README cho ChatGPT nhiều hơn |
| D11 | Bật/tắt thông báo macOS và Telegram: thêm bảng `[notify]` (`macos`, `telegram`, mặc định `true`) | Settings cần công tắc; thiếu bảng thì giữ hành vi cũ | — |
| D12 | Đóng cửa sổ = ẩn; `applicationShouldTerminateAfterLastWindowClosed = false`; Cmd+Q dùng `terminateLater` chờ backend dừng | FR-103 | — |

## Project Structure

```
macos/
├── Package.swift
├── Sources/EZVIZMonitor/        # app SwiftUI
│   ├── EZVIZMonitorApp.swift    # App, AppDelegate (Dock, Cmd+Q)
│   ├── Backend/                 # BackendController, OneShot, Messages, Locator
│   ├── Views/                   # Dashboard, CameraCard, Gallery, Settings, Activity, Preview, Onboarding
│   └── Support/                 # ThumbnailLoader, Formatting, LoginItem
├── Sources/EZVIZMonitorCore/    # logic thuần (giải mã JSON, lọc thư viện) để test
├── Tests/EZVIZMonitorCoreTests/
├── Resources/Info.plist
└── scripts/build_app.sh         # build + đóng gói + ký ad-hoc → build/EZVIZ Monitor.app
src/ezviz_monitor/
├── monitor/snapshots.py         # MỚI: ảnh định kỳ + chụp ngay
├── serve.py                     # MỚI: vòng lặp `serve`, JSON Lines
├── settings_io.py               # MỚI: settings get/set, giữ chú thích
├── status_info.py               # MỚI: số liệu dashboard dùng chung cho serve và status --json
├── launchd.py                   # + migrate_launchagent()
└── cli.py                       # + serve, settings, test-connection, migrate-launchagent, status --json đầy đủ
docs/macos-app.md                # build, cài đặt, chuyển đổi, gỡ lỗi
```

## Rủi ro

- Login Item với app ký ad-hoc: `SMAppService.mainApp` có thể đòi người dùng bật trong System Settings → app hiện trạng thái `requiresApproval` và nút mở System Settings.
- Quyền truy cập `~/Documents` (TCC) cho app mới: lần đầu macOS hỏi; từ chối thì backend báo lỗi rõ.
