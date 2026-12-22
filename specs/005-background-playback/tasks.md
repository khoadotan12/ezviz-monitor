# Tasks: 005 Tự tải video thẻ nhớ nền

## Phase 1: Nền tảng

- [X] T501 Giờ mở cửa mặc định 13:30, `media_retention_days`, `[playback] auto`, `cameras.auto_playback` trong src/ezviz_monitor/config.py
- [X] T502 Bảng `migrations`, `playback_job`, `playback_batch` và hàm truy cập trong src/ezviz_monitor/store/state.py
- [X] T503 Migration workspace 005 trong src/ezviz_monitor/migrations.py, gọi từ serve, `run` và `migrate-config`
- [X] T504 Khoá làm mới token dùng chung luồng trong src/ezviz_monitor/ezviz/client.py

## Phase 2: US1 Tự tải video

- [X] T505 `GlobalSlots`, `run_window`, `saved_parts` nhận file tải tay trong src/ezviz_monitor/playback.py
- [X] T506 Bộ điều phối `AutoPlayback`, `batch_notification`, `playback_status` trong src/ezviz_monitor/monitor/auto_playback.py
- [X] T507 Đăng ký job, dừng khi thoát, `playback_saved`, Activity "playback" trong src/ezviz_monitor/app.py, serve.py, cli.py
- [X] T508 Test 15 khung, khởi động muộn, thiếu một phần, hoãn, khởi động lại, tắt camera, thức dậy, hết hạn trong tests/integration/test_auto_playback.py

## Phase 3: US2 Lịch chụp

- [X] T509 Dời lịch sau Chụp ngay, gập về giờ mở cửa, chặn camera đang tắt trong src/ezviz_monitor/monitor/snapshots.py
- [X] T510 Test trong tests/integration/test_snapshot_timing_005.py

## Phase 4: US3 Thông báo

- [X] T511 `is_detection`, bỏ tin phát hiện người và tổng kết trong src/ezviz_monitor/monitor/modes.py, alarms.py, daily.py
- [X] T512 Bỏ tin cũ trong hàng đợi: `purge_legacy_detection` trong src/ezviz_monitor/notify/dispatcher.py
- [X] T513 Test trong tests/integration/test_detection_notifications_005.py; cập nhật test daily/clips/secret_scan

## Phase 5: US4 Dọn media theo ngày N-4

- [X] T514 Dọn media trong src/ezviz_monitor/monitor/media_retention.py, mỗi ngày một lần (`meta.last_media_cleanup`), `cleanup --dry-run`
- [X] T515 `validate-data` coi ảnh đã dọn là hết hạn trong src/ezviz_monitor/store/validate.py
- [X] T516 Test trong tests/unit/test_media_retention.py, tests/unit/test_migrations_005.py

## Phase 6: US5 App

- [X] T517 `AutoPlaybackStatus`, `playback_saved` trong macos/Sources/EZVIZMonitorCore/Models.swift, Messages.swift
- [X] T518 `AutoPlaybackRow` trên thẻ camera, làm mới màn Video thẻ nhớ, Settings tự tải và giữ media
- [X] T519 Gỡ tính năng Phân tích hôm nay: Codex.swift, CodexTests.swift, nút toolbar, Settings → Codex, mục Hoạt động "Codex"
- [X] T520 `SmokeHarness` và macos/scripts/smoke_app.sh; test Swift trong macos/Tests/EZVIZMonitorCoreTests/AutoPlaybackTests.swift

- [X] T524 [US5] App mở là tự giám sát, lỗi thì tự thử lại (`AutoStartPolicy` trong macos/Sources/EZVIZMonitorCore/AutoStartPolicy.swift, `OpeningHours` cho nhãn giờ mở cửa, `autoStartIfNeeded` trong AppModel.swift); bỏ nút Bắt đầu/Dừng/Khởi động lại, tuỳ chọn bắt đầu khi mở app và công tắc Theo dõi trên thẻ camera; test trong macos/Tests/EZVIZMonitorCoreTests/OpeningHoursTests.swift
- [X] T525 [US1] Mất mạng/ngủ không tính lần thử: `is_offline_error`, `reachable` trong src/ezviz_monitor/net.py, `SdRunner` và `_wait_network` trong src/ezviz_monitor/monitor/auto_playback.py; test trong tests/unit/test_network_loss.py và tests/integration/test_auto_playback.py

## Phase 7: Hoàn thiện

- [X] T521 README_for_ChatGPT, README.md, docs/macos-app.md, config.example.toml
- [X] T522 `uv run --system-certs pytest`, `swift test`, `macos/scripts/build_app.sh`, smoke test
- [ ] T523 Kiểm chứng với camera thật: một ngày đủ 15 khung, thông báo một tin mỗi lượt, dọn ngày N-4 (cần bạn)
