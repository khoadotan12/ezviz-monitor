# Tasks: Backend Swift cho EZVIZ Monitor

**Input**: Design documents from `/specs/100-swift-backend/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/

**Tests**: Có, vì FR-S02, FR-S04 và SC-S02 đòi kiểm tra tự động.

**Organization**: Theo 4 bước của plan = 4 user story. Chỉ sang bước sau khi mốc của bước trước đạt.

## Phase 1: Setup

- [x] T001 Thêm target `EZVIZBackend`, file chạy `ezviz-backend`, test `EZVIZBackendTests` vào macos/Package.swift

## Phase 2: Foundational

- [x] T002 [P] Giờ Việt Nam, định dạng ISO và ngày trong macos/Sources/EZVIZBackend/Support/ShopTime.swift
- [x] T003 [P] Che secret và phần truy vấn của URL (FR-S06) trong macos/Sources/EZVIZBackend/Support/Redactor.swift
- [x] T004 [P] Giá trị JSON và cách ghi ra stdout trong macos/Sources/EZVIZBackend/Support/JSONValue.swift
- [x] T005 [P] Đường dẫn dự án, trạng thái, log theo biến môi trường trong macos/Sources/EZVIZBackend/Config/Paths.swift

## Phase 3: User Story 1 - Bản mới đọc đúng những gì đang có (P1) 🎯

**Goal**: `status --json`, `settings get`, `test-connection` cho kết quả như bản cũ, chỉ đọc.

**Independent Test**: `scripts/compare_backends.py --connection` không có dòng `different` (SC-S01).

### Tests

- [x] T006 [P] [US1] Bộ mẫu cấu hình đúng/sai trong tests/shared/config_cases.json, theo data-model.md `ConfigCase.name`, `ConfigCase.toml`, `ConfigCase.error_field`, `ConfigCase.error`
- [x] T007 [US1] Python chạy bộ mẫu trong tests/unit/test_shared_cases.py (SC-S02)
- [x] T008 [US1] Swift chạy cùng bộ mẫu trong macos/Tests/EZVIZBackendTests/SharedCasesTests.swift (SC-S02)
- [x] T009 [P] [US1] Test bộ đọc TOML, `.env`, che secret trong macos/Tests/EZVIZBackendTests/ConfigFilesTests.swift
- [x] T010 [P] [US1] Test client EZVIZ bằng máy chủ giả (phân trang, mã lỗi, token hết hạn, giới hạn lượt gọi) trong macos/Tests/EZVIZBackendTests/EzvizClientTests.swift
- [x] T011 [P] [US1] Test đọc trạng thái và đếm dữ liệu, gồm "không file nào bị tạo hay đổi" (FR-S08) và DB thiếu cột, trong macos/Tests/EZVIZBackendTests/StatusTests.swift

### Implementation

- [x] T012 [P] [US1] Bộ đọc TOML (R2) trong macos/Sources/EZVIZBackend/Config/Toml.swift
- [x] T013 [P] [US1] Đọc `.env` trong macos/Sources/EZVIZBackend/Config/DotEnv.swift
- [x] T014 [US1] Cấu hình và kiểm tra (FR-S02) trong macos/Sources/EZVIZBackend/Config/Config.swift
- [x] T015 [P] [US1] Đọc state DB chỉ-đọc (R3) trong macos/Sources/EZVIZBackend/Store/StateReader.swift
- [x] T016 [P] [US1] Đếm dòng `events.jsonl`, ảnh, video, dung lượng (R8) trong macos/Sources/EZVIZBackend/Store/DataFolder.swift
- [x] T017 [US1] Client EZVIZ và bảng mã lỗi (R4, R5) trong macos/Sources/EZVIZBackend/Ezviz/EzvizClient.swift
- [x] T018 [US1] Dựng `state` theo ipc.md của 002 (FR-S01, FR-S03) trong macos/Sources/EZVIZBackend/Status/StatusBuilder.swift
- [x] T019 [US1] Ba lệnh chỉ đọc theo contracts/backend-cli.md trong macos/Sources/ezviz-backend/main.swift
- [x] T020 [US1] Lệnh đối chiếu theo contracts/parity.md trong scripts/compare_backends.py, dùng data-model.md `ParityRow.path`, `ParityRow.python`, `ParityRow.swift`, `ParityRow.result` (FR-S11)
- [x] T021 [US1] Chạy đối chiếu trên dữ liệu thật (SC-S01), xác nhận bản mới không đổi file nào (SC-S05), ghi kết quả vào specs/100-swift-backend/parity-log.md

**Checkpoint**: SC-S01, SC-S02 đạt ngày 2026-12-27 (parity-log.md).

## Phase 4: User Story 2 - Bản mới giám sát hằng ngày (P2)

**Goal**: `serve` và các lệnh ghi, chạy với thư mục riêng.

**Independent Test**: test giả lập camera qua mọi tình huống đã có ở tests/integration của bản cũ.

- [x] T022 [P] [US2] Ghi state DB (cùng `SCHEMA`, quyền 0600) và khoá `run.lock` chung với bản cũ (FR-S07) trong macos/Sources/EZVIZBackend/Store/StateStore.swift
- [x] T023 [P] [US2] Ghi `events.jsonl`, lưu ảnh, tên file, README cho ChatGPT, kiểm bằng schema của 001 (FR-S01) trong macos/Sources/EZVIZBackend/Store/ (EventsLog.swift, MediaStore.swift, ChatGPTReadme.swift)
- [x] T024 [P] [US2] Log xoay vòng có che secret (FR-S06) trong macos/Sources/EZVIZBackend/Support/LogFile.swift
- [x] T025 [US2] Bộ lập lịch, giờ mở cửa, Mac ngủ/thức trong macos/Sources/EZVIZBackend/Monitor/Scheduler.swift
- [x] T026 [US2] Lệnh chụp của client EZVIZ; chụp định kỳ và Chụp ngay (002, 005) trong macos/Sources/EZVIZBackend/Monitor/Snapshots.swift
- [x] T027 [US2] Lệnh lấy sự kiện của client EZVIZ; lấy sự kiện, chống trùng, ảnh kèm sự kiện trong macos/Sources/EZVIZBackend/Monitor/Alarms.swift
- [x] T028 [US2] Tình trạng camera, thẻ nhớ, ổ đĩa trong macos/Sources/EZVIZBackend/Monitor/Health.swift
- [x] T029 [US2] Thông báo macOS, Telegram, hàng đợi gửi lại trong macos/Sources/EZVIZBackend/Notify/Dispatcher.swift
- [x] T030 [US2] Ngày nghỉ: đặt/bỏ, xoá ảnh và video lúc đóng cửa (010, 012) trong macos/Sources/EZVIZBackend/Monitor/ClosedDays.swift
- [x] T031 [US2] Hỏi trước khi dọn, dọn N-4 và cũ hơn (005, 007, 008) trong macos/Sources/EZVIZBackend/Monitor/Cleanup.swift
- [x] T032 [US2] Bản ghi coverage hằng ngày, câu "quán đóng cửa" (012) trong macos/Sources/EZVIZBackend/Monitor/DailyJob.swift
- [x] T033 [US2] `serve` theo ipc.md của 002, dừng khi EOF hoặc mất tiến trình cha (SC-S07) trong macos/Sources/EZVIZBackend/Serve/Serve.swift
- [x] T034 [US2] `settings set` giữ chú thích, `telegram-link`, cập nhật `config.toml` một lần của 005 trong macos/Sources/EZVIZBackend/Config/SettingsWriter.swift
- [x] T035 [US2] Chuyển lệnh `migrate-launchagent [--check]` (002 FR-108, FR-S16) trong macos/Sources/EZVIZBackend/Config/LaunchAgent.swift
- [x] T036 [US2] Hành vi của 005, 007–012 (FR-S05): test giả lập tương ứng từng file ở tests/integration của bản cũ trong macos/Tests/EZVIZBackendTests/Monitor/
- [x] T037 [US2] Test mọi câu của bản Swift có bản tiếng Anh (FR-S04) trong macos/Tests/EZVIZBackendTests/MessageCatalogTests.swift
- [x] T038 [US2] Chạy `serve` với thư mục riêng, tắt thông báo, ngoài giờ mở cửa (FR-S09, FR-S10, SC-S05), ghi vào specs/100-swift-backend/parity-log.md — chụp ảnh thật ngày 2026-12-28, trong giờ mở cửa theo ngoại lệ của FR-S10

## Phase 5: User Story 3 - Bản mới tải video thẻ nhớ (P3)

**Goal**: tải tay, tự tải và clip như bản cũ.

**Independent Test**: cùng một khung giờ đã qua, hai bản lần lượt tải, so độ phủ (SC-S04).

- [x] T039 [US3] Tải và ghép đoạn 5 phút, giới hạn luồng chung, giữ `_partial` trong macos/Sources/EZVIZBackend/Playback/PlaybackDownloader.swift
- [x] T040 [US3] Tự tải theo khung 30 phút, tải bù, mất mạng, Mac ngủ, ngày nghỉ (005, 010) trong macos/Sources/EZVIZBackend/Playback/AutoPlayback.swift
- [x] T041 [US3] Clip khi có người trong macos/Sources/EZVIZBackend/Playback/Clips.swift
- [x] T042 [US3] Lệnh `playback … --ipc` trong macos/Sources/ezviz-backend/main.swift
- [x] T043 [US3] Test tải giả lập và mất mạng giữa chừng trong macos/Tests/EZVIZBackendTests/Playback/
- [x] T044 [US3] So một khung giờ thật (SC-S04, ngoại lệ của FR-S10), ghi vào specs/100-swift-backend/parity-log.md

## Phase 6: User Story 4 - Thay hẳn mà không mất gì (P4)

**Goal**: app dùng bản Swift, quay lại 1.0.x được.

**Independent Test**: cài 1.1.0, dùng một ngày, cài lại 1.0.x, dữ liệu và cài đặt còn nguyên (FR-S15).

- [x] T045 [US4] Chọn file chạy backend, gồm lệnh tải tay ở Playback.swift, trong macos/Sources/EZVIZMonitorCore/Backend.swift; mặc định Python, không thêm nút trên giao diện (FR-S03, FR-S12)
- [x] T046 [US4] Sao lưu rồi chạy giai đoạn B ba ngày mở cửa khi người dùng đồng ý (FR-S17, SC-S03), ghi vào specs/100-swift-backend/parity-log.md — bắt đầu 10:50 ngày 2026-12-28
- [x] T053 [US4] Lịch để bản cũ tải lại video 07:00–07:30 và so hằng ngày (FR-S18) trong scripts/daily_compare.py, scripts/install_daily_compare.sh; gỡ lịch trước khi phát hành
- [x] T047 [US4] Đóng gói không kèm Python (SC-S06) trong macos/scripts/build_app.sh
- [x] T048 [US4] Thử quay lại 1.0.x trên bản sao dữ liệu và state DB (FR-S15)
- [x] T049 [US4] Rà mục "Thay đổi ở 1.0.x" bên dưới trước khi phát hành (FR-S14)
- [x] T050 [US4] Đặt version 1.1.0 ở pyproject.toml, src/ezviz_monitor/__init__.py, uv.lock; tag `v1.1.0` sau khi merge (FR-S13)

## Phase 7: Polish

- [x] T051 [P] Cập nhật README.md và docs/macos-app.md: phần nào còn cần Python (FR-S16)
- [x] T052 Chạy đủ quickstart.md

## Thay đổi ở 1.0.x trong lúc làm (FR-S14)

Không có: tới lúc phát hành (31/12/2026) `main` vẫn ở `30f0879`. Mỗi thay đổi hành vi merge vào `main` sau `30f0879` phải thêm một dòng ở đây và một task.

## Dependencies & Execution Order

- Phase 1 → 2 → US1 → US2 → US3 → US4 → Polish. Không làm song song các story: US2 cần phần đọc của US1, US3 cần `serve` của US2.
- Trong US1: T012–T016 làm song song được; T014 cần T012; T018 cần T014–T016; T019 cần T017, T018.

## Parallel Example: US1

T012, T013, T015, T016 ở bốn file khác nhau; T009–T011 viết song song với chúng.

## Implementation Strategy

Dừng ở mỗi checkpoint và báo người dùng. US1 không đụng app đang dùng nên làm và thử ngay.
