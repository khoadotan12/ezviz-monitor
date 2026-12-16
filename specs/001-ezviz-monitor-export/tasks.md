---

description: "Danh sách task triển khai EZVIZ Monitor"
---

# Tasks: EZVIZ Monitor — thu thập dữ liệu camera cho phân tích AI

**Input**: Tài liệu thiết kế trong `specs/001-ezviz-monitor-export/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md

**Tests**: Có task test, vì plan.md (mục Testing và cây `tests/`) và quickstart.md (mục "Kiểm thử tự động") yêu cầu bộ test unit, contract và integration. Test viết trước và phải FAIL trước khi làm phần code tương ứng. Không test nào gọi API thật (research.md R14).

**Organization**: Task chia theo user story, để làm và kiểm thử từng story riêng.

## Format: `[ID] [P?] [Story] Mô tả`

- **[P]**: chạy song song được (khác file, không phụ thuộc task chưa xong)
- **[Story]**: user story trong spec.md (US1…US7)
- Mỗi task ghi rõ file cần tạo hoặc sửa

## Path Conventions

- Một project Python: `src/ezviz_monitor/` và `tests/` ở gốc repo (plan.md › Project Structure).
- Thư mục state: `~/Library/Application Support/ezviz-monitor/`. Thư mục log: `~/Library/Logs/ezviz-monitor/`.
- Lệnh chạy: `uv run ezviz-monitor <lệnh>` (contracts/cli.md).

## Quy ước trích dẫn data-model.md

Ràng buộc của từng trường nằm ở data-model.md. Task chỉ trích dẫn trường, không chép lại ràng buộc. Tên thực thể dùng trong trích dẫn:

| Tên trong task | Mục trong data-model.md |
|----------------|-------------------------|
| `Secrets.<BIẾN>` | §1 Secrets (`.env`) |
| `Config.<trường>`, ví dụ `Config.schedule.open_start` | §2 Config (`config.toml`) |
| `Camera.<trường>` | §2 Camera (`[[cameras]]`) |
| `token.*`, `camera_state.*`, `checkpoint.*`, `seen_alarm.*`, `outbox.*`, `day_job.*`, `meta.*` | §3 State DB (tên bảng.tên cột) |
| `Record.<trường>` | §4 Bản ghi metadata (một dòng `events.jsonl`) |
| `MediaFile` | §5 Đặt tên file media |
| `ClipWindow` | §6 Cửa sổ clip |

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Khởi tạo project Python theo plan.md.

- [X] T001 Tạo `pyproject.toml`: tên `ezviz-monitor`, Python 3.11, layout `src/`, phụ thuộc chạy `httpx`, `python-dotenv`, `tomli-w`; nhóm dev `pytest`, `respx`, `jsonschema`; script `ezviz-monitor = "ezviz_monitor.cli:main"`; khai báo package data cho file schema của T006; tạo thêm file `.python-version` ghi `3.11`, trong `pyproject.toml`
- [X] T002 [P] Tạo khung package theo plan.md › Source Code: `__init__.py` cho `src/ezviz_monitor/` và các gói con `ezviz/`, `store/`, `monitor/`, `notify/`; `__main__.py` gọi `cli.main()`; tạo thư mục `tests/unit/`, `tests/contract/`, `tests/integration/`, `tests/fixtures/ezviz/` trong `src/ezviz_monitor/__main__.py`
- [X] T003 [P] Tạo `.gitignore` theo contracts/config.md, thêm `__pycache__/`, `.pytest_cache/`, `*.part`, `.DS_Store`, `.claude/settings.local.json` (FR-022, FR-023) trong `.gitignore`
- [X] T004 [P] Tạo `.env.example` đúng nội dung contracts/config.md, chú thích tiếng Việt, không có giá trị thật (FR-034; data-model.md: `Secrets.EZVIZ_APP_KEY`, `Secrets.EZVIZ_APP_SECRET`, `Secrets.EZVIZ_API_BASE`, `Secrets.EZVIZ_VALIDATE_CODE_<TÊN>`, `Secrets.TELEGRAM_BOT_TOKEN`, `Secrets.TELEGRAM_CHAT_ID`) trong `.env.example`
- [X] T005 [P] Tạo `config.example.toml` đúng nội dung contracts/config.md (FR-036) trong `config.example.toml`
- [X] T006 [P] Sao chép nguyên văn `specs/001-ezviz-monitor-export/contracts/events-jsonl.schema.json` vào package để lệnh `validate-data` đọc lúc chạy, trong `src/ezviz_monitor/store/events-jsonl.schema.json`
- [X] T007 Chạy `uv sync --system-certs` để tạo `.venv` và file khoá phiên bản; kiểm tra `uv run python -c "import ezviz_monitor"` chạy được, trong `uv.lock`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Phần lõi mà mọi user story đều dùng: cấu hình, log che secret, khoá tiến trình, EZVIZ client, state DB, ghi `events.jsonl`, lưu media, chế độ theo giờ, thông báo 2 kênh, scheduler, nhận sự kiện, khung CLI.

**⚠️ CRITICAL**: Chưa xong phase này thì chưa làm user story nào.

### Tests cho phần lõi (viết trước, phải FAIL)

- [X] T008 [P] Fixture dùng chung: `FakeClock` đặt giờ được; project tạm có `.env` (secret giả, dễ tìm khi quét) và `config.toml` 2 camera (C6N là camera cửa); state DB tạm; bộ thu thông báo giả cho macOS (thay `subprocess.run` của `osascript`) và Telegram (`respx`), trong `tests/conftest.py`
- [X] T009 [P] Phản hồi EZVIZ mẫu cho 8 endpoint trong contracts/ezviz-api.md, gồm cả trường hợp thành công và các mã lỗi trong bảng "Ánh xạ lỗi → hành vi": `token_get.json`, `device_list.json`, `device_info.json`, `device_status.json`, `alarm_list.json`, `capture.json`, `encrypt_off.json`, `live_address.json`, `errors.json` trong `tests/fixtures/ezviz/`
- [X] T010 [P] Unit test cấu hình: giá trị mặc định đúng; mỗi trường Config và Camera ở data-model.md §2 khi vi phạm ràng buộc đều báo lỗi kèm tên trường, kể cả khi không có hoặc có 2 camera cửa; thiếu `Secrets.EZVIZ_APP_KEY` hoặc `Secrets.EZVIZ_APP_SECRET` → `ConfigError`, trong `tests/unit/test_config.py`
- [X] T011 [P] Unit test che secret (R13): mọi giá trị secret đã đăng ký và `token.access_token` bị thay bằng `***` trong log; query string của URL bị che; log của `httpx` không lộ token Telegram, trong `tests/unit/test_logging_setup.py`
- [X] T012 [P] Unit test đặt tên media theo data-model.md §5 (`MediaFile`): giờ địa phương, hậu tố khi trùng tên, không còn file `.part` sau khi ghi xong, đường dẫn trả về tương đối với `data/` và dùng `/`, trong `tests/unit/test_media.py`
- [X] T013 [P] Unit test `events.jsonl` (R10): mỗi bản ghi đúng một dòng; dòng cuối ghi dở bị cắt khi mở file; chỉ mục `id` dựng lúc khởi động; đọc "dòng cuối của mỗi `id`", trong `tests/unit/test_events_log.py`
- [X] T014 [P] Unit test chế độ theo giờ (R12): `window` tính theo giờ xảy ra sự kiện, không theo giờ xử lý; đúng tại hai mốc `open_start` và `open_end`; điều kiện đến hạn của job buổi sáng, trong `tests/unit/test_modes.py`
- [X] T015 [P] Contract test EZVIZ client với `respx` và fixture T009: parse đúng 8 endpoint; lấy token ở `EZVIZ_API_BASE` rồi gọi các lệnh khác ở `areaDomain`; mã `10002` → lấy token mới và gọi lại 1 lần; các mã khác → đúng exception và thông điệp tiếng Việt, trong `tests/contract/test_ezviz_client.py`
- [X] T016 [P] Contract test schema: bản ghi mọi `type` do `events_log` tạo đều hợp lệ theo `contracts/events-jsonl.schema.json` (dùng `jsonschema`); file schema trong package giống hệt file trong contracts, trong `tests/contract/test_events_schema.py`
- [X] T017 [P] Contract test Telegram: `sendMessage`, `sendPhoto`, `sendMediaGroup`, `getUpdates` gọi đúng endpoint và payload; lỗi 401/400 → thông điệp tiếng Việt, trong `tests/contract/test_telegram.py`
- [X] T018 [P] Integration test outbox (FR-016): Telegram gửi được thì tin đi ngay, không vào outbox; Telegram lỗi thì thông báo macOS vẫn hiện, tin vào outbox và được thử lại; tin quá hạn được gộp thành đúng 1 tin "chưa gửi được" khi Telegram gửi lại được, trong `tests/integration/test_outbox.py`
- [X] T019 [P] Integration test nhận sự kiện: khử trùng theo `alarmId`; tiến trình chết giữa bước "append JSONL" và "INSERT `seen_alarm`" thì lần sau không ghi lại; `image_status` đủ 4 trường hợp `ok`, `missing`, `failed`, `encrypted`; sự kiện ngoài giờ không bất thường chỉ có metadata, không có ảnh (FR-039a); giữ nguyên `alarmType`/`alarmName` (FR-009), trong `tests/integration/test_alarm_ingest.py`

### Implementation cho phần lõi

- [X] T020 `Clock` với `now()` có múi giờ địa phương, `SystemClock`, `FakeClock`; hàm đổi epoch ms ↔ datetime, định dạng ISO 8601 có offset, ngày `YYYY-MM-DD` và tên file `YYYY-MM-DD_HH-MM-SS`, trong `src/ezviz_monitor/clock.py`
- [X] T021 [P] Đọc `.env` (python-dotenv) và `config.toml` (`tomllib`) thành dataclass bất biến; kiểm tra theo data-model.md: `Secrets.EZVIZ_APP_KEY`, `Secrets.EZVIZ_APP_SECRET`, `Secrets.EZVIZ_API_BASE`, `Secrets.TELEGRAM_BOT_TOKEN`, `Secrets.TELEGRAM_CHAT_ID`, `Config.data_dir`, `Config.retention_days`, `Config.schedule.open_start`, `Config.schedule.open_end`, `Config.schedule.daily_job_delay_minutes`, `Config.schedule.alarm_poll_seconds`, `Config.schedule.status_poll_seconds`, `Config.schedule.sd_check_hours`, `Config.schedule.snapshot_minutes`, `Config.schedule.door_snapshot_seconds`, `Config.abnormal.alarm_types`, `Config.abnormal.notify_group_seconds`, `Config.customer.person_alarm_types`, `Config.clips.enabled`, `Config.clips.pre_seconds`, `Config.clips.post_seconds`, `Config.clips.merge_gap_seconds`, `Config.clips.max_seconds`, `Config.clips.max_concurrent`, `Config.clips.height`, `Config.clips.fps`, `Config.clips.keep_source`, `Config.disk.min_free_gb`, `Config.cameras`, `Camera.name`, `Camera.serial`, `Camera.channel`, `Camera.door`, `Camera.door_description`, `Camera.enabled`; đường dẫn mặc định của thư mục state và log; lỗi → `ConfigError` (mã thoát 2) kèm tên trường (FR-024, FR-036), trong `src/ezviz_monitor/config.py`
- [X] T022 [P] Log xoay vòng vào thư mục log (R13) và `SecretRedactingFilter` gắn vào mọi handler: hàm `register_secret(value)` được gọi ngay khi đọc secret (data-model.md: `Secrets.EZVIZ_APP_KEY`, `Secrets.EZVIZ_APP_SECRET`, `Secrets.EZVIZ_VALIDATE_CODE_<TÊN>`, `Secrets.TELEGRAM_BOT_TOKEN`, `Secrets.TELEGRAM_CHAT_ID`, `token.access_token`); che query string của URL; đặt logger `httpx`/`httpcore` ở mức WARNING vì URL Telegram chứa token (FR-022, SC-007), trong `src/ezviz_monitor/logging_setup.py`
- [X] T023 [P] Khoá một tiến trình bằng `fcntl.flock` trên file lock trong thư mục state, giữ suốt đời tiến trình; đã có tiến trình khác giữ khoá → `LockHeld` (mã thoát 4) (FR-004), trong `src/ezviz_monitor/lock.py`
- [X] T024 [P] Exception cho từng nhóm mã trong bảng "Ánh xạ lỗi → hành vi" của contracts/ezviz-api.md, mỗi nhóm có thông điệp tiếng Việt và cách sửa; nhóm lỗi xác thực → `AuthError` (mã thoát 3); mã lạ → `EzvizError` chung (FR-037), trong `src/ezviz_monitor/ezviz/errors.py`
- [X] T025 [P] State DB SQLite: tạo file quyền 0600 trong thư mục state, bật WAL để lệnh `status` đọc được khi tiến trình nền đang ghi; tạo 7 bảng và hàm truy cập theo data-model.md §3: `token.access_token`, `token.area_domain`, `token.expire_at_ms`, `camera_state.serial`, `camera_state.name`, `camera_state.online`, `camera_state.last_online_at`, `camera_state.disk_num`, `camera_state.disk_state`, `camera_state.disk_ok`, `camera_state.last_sd_check_at`, `camera_state.missing_from_account`, `camera_state.encrypted`, `checkpoint.last_alarm_time_ms`, `checkpoint.last_poll_at`, `seen_alarm.alarm_id`, `seen_alarm.serial`, `seen_alarm.alarm_time_ms`, `seen_alarm.record_id`, `seen_alarm.image_status`, `outbox.id`, `outbox.kind`, `outbox.payload`, `outbox.attempts`, `outbox.next_attempt_at`, `outbox.status`, `day_job.date`, `day_job.camera`, `day_job.clips_status`, `day_job.clips_total`, `day_job.clips_done`, `day_job.fallback_reason`, `day_job.summary_sent_at`, `day_job.coverage_written`, `day_job.attempts`, `day_job.next_attempt_at`, `meta.first_run_date` (ghi khi tạo DB lần đầu), trong `src/ezviz_monitor/store/state.py`
- [X] T026 [P] Ghi `events.jsonl` (R10, FR-018, FR-021): `append(record)` ghi cả dòng kèm `\n` bằng một lần `write()`, rồi `flush` và `os.fsync`; có `threading.Lock` vì job buổi sáng chạy ở luồng riêng; khi mở file thì cắt dòng cuối ghi dở và dựng chỉ mục `id`; `read_latest()` trả dòng cuối của mỗi `id`; hàm tạo bản ghi điền và kiểm tra theo data-model.md §4: `Record.id`, `Record.type`, `Record.camera`, `Record.device_serial`, `Record.timestamp`, `Record.date`, `Record.window`, `Record.abnormal`, `Record.source`, `Record.camera_online`, `Record.event_type`, `Record.event_name`, `Record.image`, `Record.image_status`, `Record.clip`, `Record.clip_start`, `Record.clip_end`, `Record.duration_s`, `Record.alarm_ids`, `Record.clip_status`, `Record.status_kind`, `Record.detail`, `Record.open_start`, `Record.open_end`, `Record.events_count`, `Record.person_events_count`, `Record.clips_count`, `Record.clips_total_s`, `Record.scheduled_count`, `Record.gaps`, `Record.clip_fallback_reason`, trong `src/ezviz_monitor/store/events_log.py`
- [X] T027 [P] Lưu file media theo data-model.md §5 (`MediaFile`): tạo tên theo giờ địa phương, thêm hậu tố khi trùng, ghi `.part` rồi `os.replace`; `download(url, dest)` bằng `httpx` stream; trả đường dẫn tương đối với `data/`; log URL đã che query string (FR-017), trong `src/ezviz_monitor/store/media.py`
- [X] T028 [P] Chế độ theo giờ (R12): `window_for(t)` theo `Config.schedule.open_start` và `Config.schedule.open_end`; `is_abnormal(alarm_type, t)` theo `Config.abnormal.alarm_types`; `is_person(alarm_type)` theo `Config.customer.person_alarm_types`; `daily_job_due(date, now)` theo `Config.schedule.daily_job_delay_minutes` (data-model.md) (FR-025, FR-039), trong `src/ezviz_monitor/monitor/modes.py`
- [X] T029 [P] Thông báo macOS bằng `osascript`: truyền tiêu đề và nội dung qua `argv` (`on run argv`), không ghép chuỗi vào script; chỉ có tiêu đề và 1 dòng (contracts/notifications.md), trong `src/ezviz_monitor/notify/macos.py`
- [X] T030 [P] Client Telegram Bot API bằng `httpx`: `send_message`, `send_photo` (file cục bộ trong `data/`), `send_media_group`, `get_updates`; token lấy từ `Secrets.TELEGRAM_BOT_TOKEN` (data-model.md) và không bao giờ vào log; lỗi 401/400 → `TelegramConfigError` có thông điệp tiếng Việt (FR-037), trong `src/ezviz_monitor/notify/telegram.py`
- [X] T031 [P] Scheduler (R9, FR-002): vòng lặp tick vài giây theo `Clock`, đăng ký job theo chu kỳ; tick cách tick trước quá 2 lần `Config.schedule.alarm_poll_seconds` (data-model.md) nghĩa là Mac vừa thức dậy: chạy các handler "vừa thức dậy" (bắt kịp) trước, dời job đăng ký `skip_on_wake` (poll sự kiện) sang chu kỳ sau, rồi mới chạy mỗi job quá hạn khác một lần; exception của một job (kể cả mất mạng) chỉ ghi log, không dừng vòng lặp; ghi `<data_dir>/.heartbeat` mỗi phút để `install` kiểm tra quyền ghi (research.md R9), trong `src/ezviz_monitor/monitor/scheduler.py`
- [X] T032 EZVIZ client lõi (R2, R8): `POST` form-urlencoded, thành công khi `code == "200"`; lấy token ở `Secrets.EZVIZ_API_BASE`, rồi dùng `token.area_domain` cho mọi lệnh khác; lưu và làm mới token theo `token.access_token` và `token.expire_at_ms` (data-model.md); gặp `10002` thì lấy token mới và gọi lại đúng 1 lần; nhóm lỗi giới hạn gọi → backoff luỹ thừa tới 15 phút; đăng ký `accessToken` vào bộ lọc log, trong `src/ezviz_monitor/ezviz/client.py`
- [X] T033 Các hàm endpoint theo bảng 1–8 của contracts/ezviz-api.md, trả dataclass đã parse: `device_list` (lấy hết các trang), `device_info`, `device_status` (gồm `cloudStatus`), `alarm_list` (lấy hết các trang), `capture`, `encrypt_off`, `live_address` (tham số `type`, `protocol`, `startTime`, `stopTime`), trong `src/ezviz_monitor/ezviz/client.py`
- [X] T034 Dispatcher 2 kênh (FR-016): mỗi thông báo hiện macOS ngay và gửi Telegram ngay; chỉ khi gửi lỗi mới vào outbox, xử lý hàng đợi theo data-model.md: `outbox.kind`, `outbox.payload`, `outbox.attempts`, `outbox.next_attempt_at`, `outbox.status`; `flush_outbox()` gửi các tin đến hạn; tin quá hạn gửi theo mẫu "Tin chưa gửi được" ở contracts/notifications.md, trong `src/ezviz_monitor/notify/dispatcher.py`
- [X] T035 Nhận sự kiện, phần lấy và phân loại (R5): với mỗi camera đang bật, lấy khoảng thời gian theo `checkpoint.last_alarm_time_ms` (data-model.md; camera chưa có checkpoint thì chỉ lấy từ `now − 24 giờ`, FR-006); bỏ `alarmId` đã có trong `seen_alarm.alarm_id` hoặc trong chỉ mục `id` của `events.jsonl`; tính `Record.window` và `Record.abnormal` theo giờ sự kiện (T028); giữ `alarmType`, `alarmName` vào `Record.event_type`, `Record.event_name` (FR-006, FR-009), trong `src/ezviz_monitor/monitor/alarms.py`
- [X] T036 Nhận sự kiện, phần lưu: theo đúng thứ tự an toàn ở data-model.md §3 `seen_alarm` (ảnh `.part` → rename → append JSONL + fsync → INSERT `seen_alarm` và cập nhật `checkpoint.last_alarm_time_ms` trong 1 transaction); `Record.id` = `ezviz-<alarmId>`; tải ảnh ngay vì URL hết hạn; đặt `Record.image_status` và `seen_alarm.image_status` (data-model.md), không lưu file ảnh còn mã hoá; sự kiện ngoài giờ không bất thường chỉ ghi metadata (FR-039a); sau mỗi lần lấy sự kiện của một camera thành công (poll hay bắt kịp) thì ghi `checkpoint.last_poll_at` = giờ hiện tại (data-model.md), kể cả khi không có sự kiện mới; hàm `ingest(camera, source)` trả danh sách bản ghi mới để các job dùng lại (FR-002, FR-008, FR-026), trong `src/ezviz_monitor/monitor/alarms.py`
- [X] T037 Khung CLI theo contracts/cli.md: argparse với mọi lệnh con (lệnh chưa làm in "chưa hỗ trợ"); ánh xạ exception → mã thoát 0–5; thông điệp tiếng Việt; secret chỉ hiện dạng `****abcd`; lệnh `run`: lock → log → config → state → mở `events.jsonl` → ghi `<data_dir>/.heartbeat` ngay, trước khi bắt kịp, để `install` kiểm tra quyền sớm (research.md R9) → đăng ký job `flush_outbox` (FR-016) → scheduler (FR-001…FR-004), trong `src/ezviz_monitor/cli.py`

**Checkpoint**: Test T010–T019 đạt. `uv run ezviz-monitor run` chạy và ghi heartbeat; chạy lần thứ hai thì thoát mã 4.

---

## Phase 3: User Story 1 - Thiết lập lần đầu: tài khoản EZVIZ, camera, Telegram (Priority: P1) 🎯 MVP

**Goal**: Một lệnh `setup` dẫn người dùng từ tài khoản EZVIZ tới lúc tool tự chạy khi đăng nhập Mac. Chạy Spike S0 để chốt những điểm chưa kiểm chứng trước khi làm các story phụ thuộc.

**Independent Test**: spec.md › User Story 1 › Independent Test; kịch bản US1 trong quickstart.md.

### Tests for User Story 1

- [X] T038 [P] [US1] Integration test `setup` với `respx` và input giả: liệt kê toàn bộ camera; chọn bằng `2,5` và bằng serial; serial không có trong tài khoản bị từ chối và không lưu; tên ngắn mặc định là tên trong app đã bỏ ký tự đặc biệt; key sai (`10030`) → mã thoát 3 và không in secret; chạy lại thì hiện cấu hình hiện tại, không đụng `data/` (US1 kịch bản 2–5, 9), trong `tests/integration/test_setup_wizard.py`
- [X] T039 [P] [US1] Unit test tạo plist LaunchAgent theo research.md R9: `RunAtLoad`, `KeepAlive`, `ThrottleInterval`, `WorkingDirectory`, `PATH` có `/opt/homebrew/bin`, chương trình là python trong `.venv` với `-m ezviz_monitor run`, trong `tests/unit/test_launchd.py`

### Implementation for User Story 1

- [X] T040 [P] [US1] Hướng dẫn thiết lập tiếng Việt (FR-033): đăng ký EZVIZ Open Platform bằng chính tài khoản app và chọn đúng khu vực; tạo application, lấy appKey/appSecret; `cp .env.example .env` rồi điền; tạo bot Telegram với @BotFather và nhắn `/start`; tắt mã hoá video (trong app EZVIZ, hoặc để `setup` tắt bằng mã xác minh); cấp quyền Full Disk Access cho python trong `.venv`; cách sửa từng lỗi ở FR-037; giới hạn gói miễn phí cần tự kiểm tra (research.md S0-6); sửa tay `config.toml` xong thì chạy `restart`, trong `docs/huong-dan-thiet-lap.md`
- [X] T041 [P] [US1] LaunchAgent (R9): tạo và xoá `~/Library/LaunchAgents/com.local.ezviz-monitor.plist` (chương trình là đường dẫn thật của python trong `.venv`, stdout/stderr vào thư mục log); `bootstrap`, `bootout`, `kickstart -k` qua `launchctl` với `gui/<uid>`; `is_running()`; kiểm tra quyền TCC bằng cách chờ `<data_dir>/.heartbeat` cập nhật trong tối đa 90 giây; không thấy thì đọc log stderr của agent: có `Operation not permitted` thì in hướng dẫn cấp quyền kèm `os.path.realpath(sys.executable)`, lỗi khác thì in lỗi đó và đường dẫn log (FR-001, FR-003, FR-038), trong `src/ezviz_monitor/launchd.py`
- [X] T042 [US1] Bước "Tài khoản EZVIZ" của `setup`: đọc `.env`, hiện key dạng `****abcd`, lấy token, in `areaDomain`; phân biệt sai key/secret, appKey bị khoá, sai khu vực, tài khoản developer không thấy camera nào (`device_list` rỗng); mỗi lỗi kèm cách sửa (FR-035, FR-037), trong `src/ezviz_monitor/setup_wizard.py`
- [X] T043 [US1] Bước "Chọn camera": in bảng toàn bộ camera (STT, tên trong app, serial, model, online, mã hoá, đang theo dõi); nhận STT dạng `2,5` hoặc danh sách serial; đối chiếu từng serial với `device_list`; hỏi tên ngắn (gợi ý mặc định theo quy tắc bỏ dấu của `Camera.name`), camera cửa (bắt buộc chọn) và mô tả vị trí cửa theo data-model.md: `Camera.name`, `Camera.serial`, `Camera.door`, `Camera.door_description`, `Camera.enabled`; chỉ thay khối `[[cameras]]` trong `config.toml` (chưa có file thì tạo từ `config.example.toml`), mọi dòng khác kể cả chú thích giữ nguyên; `tomli_w` chỉ dùng để tuần tự hoá giá trị; chạy lại thì hiện cấu hình hiện tại và cho sửa (FR-024, FR-035, FR-036), trong `src/ezviz_monitor/setup_wizard.py`
- [X] T044 [US1] Bước "Mã hoá video": camera có `isEncrypt = 1` thì cảnh báo ảnh và clip của camera đó sẽ không dùng được, hỏi `[y/N]`; lấy mã từ `Secrets.EZVIZ_VALIDATE_CODE_<TÊN>` (data-model.md) hoặc nhập ẩn bằng `getpass`, đăng ký mã vào bộ lọc log trước khi gọi `encrypt_off`; người dùng từ chối thì in cách tắt trong app EZVIZ (US1 kịch bản 6), trong `src/ezviz_monitor/setup_wizard.py`
- [X] T045 [US1] Bước "Telegram": kiểm tra `Secrets.TELEGRAM_BOT_TOKEN`; nếu `Secrets.TELEGRAM_CHAT_ID` trống (data-model.md) thì nhắc nhắn `/start` cho bot, lấy chat ID bằng `get_updates` rồi ghi vào `.env` bằng `dotenv.set_key` (không in token); gửi tin thử; báo rõ token hoặc chat ID sai (US1 kịch bản 7, FR-037), trong `src/ezviz_monitor/setup_wizard.py`
- [X] T046 [US1] Bước "Tự chạy" và tóm tắt: gọi `launchd.install()`, hoặc khởi động lại agent nếu đã cài để tiến trình nền đọc cấu hình mới; in tóm tắt (số camera, camera cửa, giờ mở cửa, kênh thông báo, thư mục dữ liệu); kết thúc bằng "Sẵn sàng" hoặc danh sách bước còn thiếu; `--section ezviz|cameras|telegram|autostart` chạy riêng từng bước (US1 kịch bản 8, FR-035), trong `src/ezviz_monitor/setup_wizard.py`
- [X] T047 [US1] Lệnh CLI `setup`, `install`, `uninstall` (giữ `data/`, `config.toml`, `.env`), `start`, `stop`, `restart`, `test-notify` (gửi Telegram trực tiếp, báo ngay gửi được hay lỗi gì), và `status` bản cơ bản (tiến trình có chạy không, pid, chế độ hiện tại, `checkpoint.last_poll_at` gần nhất) (FR-005, FR-016, FR-038), trong `src/ezviz_monitor/cli.py`
- [X] T048 [US1] Lệnh Spike S0 theo contracts/cli.md: `cameras` (S0-1); `alarms --camera --since --raw` (S0-2, S0-3; URL có token bị che); `probe-capture` (S0-5); `probe-playback --minutes --at --concurrent` (S0-4: thử HLS rồi FLV, `type=2` rồi `type=3` nếu `cloudStatus = 1`, ghi bằng `ffmpeg -t`, in protocol, thời lượng thực, tốc độ tải và thời gian chờ trước khi có hình; `--concurrent 2` thử 2 luồng cùng lúc; không đạt → mã thoát 5; đạt → gợi ý `clips.enabled = true` và `clips.max_concurrent`), trong `src/ezviz_monitor/cli.py`
- [ ] T049 [US1] ⚠️ Cần `.env` thật của người dùng: chạy Spike S0 theo quickstart.md; ghi kết quả S0-1…S0-6 vào bảng Spike S0; điền `customer.person_alarm_types`, `clips.enabled` và `clips.max_concurrent` vào cả `config.toml` đang dùng lẫn `config.example.toml`; ghi thời gian mỗi clip và kết quả thử 2 luồng (SC-010); nếu chỉ chạy được 1 luồng thì ghi số clip tối đa xử lý được trong 30 phút và hỏi người dùng có hạ ngưỡng SC-010 không; S0-1 thất bại thì dừng và báo người dùng, trong `specs/001-ezviz-monitor-export/research.md`

**Checkpoint**: US1 chạy được độc lập. Đã biết kết quả S0-4 trước khi làm US7.

---

## Phase 4: User Story 2 - Bắt kịp sự kiện xảy ra lúc Mac tắt (Priority: P1)

**Goal**: Mở Mac là tool tự kéo về sự kiện xảy ra lúc Mac tắt, không lưu trùng, và gửi 1 tin tổng hợp.

**Independent Test**: spec.md › User Story 2 › Independent Test; kịch bản US2 trong quickstart.md.

### Tests for User Story 2

- [X] T050 [P] [US2] Integration test: tool tắt từ 22:00, C6N có 3 sự kiện; sau khi `run` khởi động có 3 ảnh trong `snapshots/C6N/`, 3 dòng `source: "catchup"` với `camera_online: null`, và đúng 1 tin tổng hợp (US2 kịch bản 1, US3 kịch bản 6); lặp lại khi Mac ngủ (đồng hồ nhảy 10 giờ trong lúc `run` đang chạy): kết quả giống hệt, không có tin riêng cho từng sự kiện (FR-002), trong `tests/integration/test_catchup.py`
- [X] T051 [P] [US2] Integration test khởi động lại 10 lần liên tiếp trên cùng dữ liệu giả: số ảnh và số `id` không đổi sau lần đầu (SC-003, US2 kịch bản 2), trong `tests/integration/test_restart_dedupe.py`
- [X] T052 [P] [US2] Integration test khối lượng và gián đoạn: 200 sự kiện qua 4 trang đều được lưu (SC-001); lần chạy đầu chưa có checkpoint → chỉ lấy sự kiện trong 24 giờ gần nhất (FR-006); ảnh `failed` được tải lại ở lượt thử sau, ảnh `encrypted` không bị thử lại (T055); Mac tắt hơn 7 ngày → khoảng không lấy lại được có trong log và trong tin tổng hợp; Mac thức dậy sau khi ngủ → chạy bắt kịp mà không cần khởi động lại (FR-002), trong `tests/integration/test_catchup_volume.py`

### Implementation for User Story 2

- [X] T053 [US2] Job bắt kịp: chạy một lần khi `run` khởi động, mỗi khi scheduler báo "vừa thức dậy", và khi poll phát hiện vừa mất mạng lâu (T062); gọi `ingest(camera, source="catchup")` cho mọi camera đang bật, đặt `Record.camera_online` (data-model.md) là `null`; phần thời gian vượt giới hạn 7 ngày của cloud được ghi log cảnh báo và giữ lại cho tin tổng hợp (FR-006, FR-027, edge case "Mac tắt lâu"), trong `src/ezviz_monitor/monitor/alarms.py`
- [X] T054 [US2] Tin tổng hợp sau mỗi lượt bắt kịp có sự kiện mới (FR-015): theo mẫu "Bắt kịp khi mở Mac" ở contracts/notifications.md (bất thường ngoài giờ kèm giờ; lượt có người trong giờ mở cửa chỉ đếm), kèm tối đa 10 ảnh bất thường qua `send_media_group`; không gửi tin riêng cho từng sự kiện, trong `src/ezviz_monitor/monitor/alarms.py`
- [X] T055 [US2] Thử tải lại ảnh chưa có (edge case "không tải được ảnh"): job 10 phút một lần chọn các dòng có `seen_alarm.image_status` là `missing` hoặc `failed` và `seen_alarm.alarm_time_ms` trong 24 giờ (data-model.md); không thử lại `encrypted`, vì ảnh chụp lúc camera bật mã hoá tải lại vẫn bị mã hoá; gọi lại `alarm_list` quanh thời điểm đó để lấy URL mới; tải được thì append dòng mới cùng `Record.id` (quy tắc dòng cuối ở data-model.md §4) và cập nhật `seen_alarm.image_status`, trong `src/ezviz_monitor/monitor/alarms.py`
- [X] T056 [US2] Trong `run`: chạy job bắt kịp trước khi vào vòng lặp, gắn job bắt kịp vào sự kiện "vừa thức dậy", đăng ký job thử tải lại ảnh, trong `src/ezviz_monitor/cli.py`

**Checkpoint**: US2 chạy được độc lập; kịch bản US2 trong quickstart.md đạt.

---

## Phase 5: User Story 3 - Cảnh báo bất thường và thông báo theo giờ (Priority: P1)

**Goal**: Khi Mac mở, ngoài giờ thì báo ngay mọi bất thường qua macOS và Telegram; trong giờ mở cửa chỉ ghi, không báo từng lượt khách; camera offline/online thì giờ nào cũng báo, mỗi lần đổi trạng thái 1 tin.

**Independent Test**: spec.md › User Story 3 › Independent Test; kịch bản US3 trong quickstart.md.

### Tests for User Story 3

- [X] T057 [P] [US3] Integration test ngoài giờ: sự kiện lúc 22:30 → 1 thông báo macOS và 1 tin Telegram có ảnh (tên camera, loại sự kiện, giờ), dòng có `abnormal: true` và `window: "after_hours"`; 4 sự kiện trong 1 phút → tin đầu gửi ngay, 3 sự kiện sau gộp thành 1 tin; sau khi bắt kịp lúc khởi động, lượt poll đầu tiên chạy như poll bình thường; mất mạng 2 giờ (poll lỗi liên tục) rồi có mạng lại → sự kiện trong khoảng đó có `source: "catchup"` và chỉ 1 tin tổng hợp (US3 kịch bản 1, 7; SC-002; FR-002), trong `tests/integration/test_after_hours.py`
- [X] T058 [P] [US3] Integration test giờ mở cửa: sự kiện lúc 08:15 ở camera cửa → không có thông báo nào, dòng có `window: "customer_count"` và `abnormal: false` (US3 kịch bản 2), trong `tests/integration/test_opening_hours.py`
- [X] T059 [P] [US3] Integration test online/offline: C6N offline qua 5 lần poll → đúng 1 thông báo và 1 bản ghi `status`; online lại → 1 thông báo; camera biến mất khỏi `device_list` → báo 1 lần rồi ngừng theo dõi camera đó; ngoài giờ chỉ bản ghi `offline` có `abnormal: true` (US3 kịch bản 4, 5; SC-006; FR-039; edge case camera bị xoá khỏi tài khoản), trong `tests/integration/test_online_status.py`

### Implementation for User Story 3

- [X] T060 [P] [US3] Gộp tin kiểu "tin đầu gửi ngay" (FR-015): theo từng camera, sự kiện bất thường đầu tiên gửi ngay; các sự kiện tiếp theo trong khoảng `Config.abnormal.notify_group_seconds` (data-model.md) được gom lại, hết khoảng thì gửi 1 tin "thêm N sự kiện" kèm tối đa 10 ảnh theo mẫu ở contracts/notifications.md, trong `src/ezviz_monitor/notify/dispatcher.py`
- [X] T061 [P] [US3] Theo dõi online/offline (R3): gọi `device_list` mỗi `Config.schedule.status_poll_seconds`; chuyển trạng thái theo sơ đồ ở data-model.md §3 với `camera_state.online`, `camera_state.last_online_at`, `camera_state.missing_from_account`; cập nhật `camera_state.encrypted` từ `isEncrypt`; mỗi lần đổi trạng thái ghi 1 bản ghi `status` với `Record.status_kind` và `Record.abnormal` (data-model.md §4), rồi gửi 1 thông báo (FR-012, FR-014, FR-039, SC-006), trong `src/ezviz_monitor/monitor/health.py`
- [X] T062 [P] [US3] Job poll sự kiện mỗi `Config.schedule.alarm_poll_seconds` (data-model.md): gọi `ingest(camera, source="live")`, `Record.camera_online` lấy từ `camera_state.online` (FR-007); nếu `checkpoint.last_poll_at` (data-model.md) cũ hơn 2 chu kỳ poll (mất mạng lâu) thì lượt này gọi job bắt kịp thay cho poll (FR-002), trong `src/ezviz_monitor/monitor/alarms.py`
- [X] T063 [US3] Báo theo chế độ (FR-014, FR-039): bản ghi mới có `abnormal = true` → gửi qua phần gộp tin của T060, kèm ảnh, theo mẫu "Bất thường (ngoài giờ)" ở contracts/notifications.md; trong giờ mở cửa không gửi gì cho từng lượt, trong `src/ezviz_monitor/monitor/alarms.py`
- [X] T064 [P] [US3] Báo lỗi xác thực và giới hạn gọi (FR-014, R8): job gặp `AuthError` hoặc nhóm lỗi giới hạn gọi → giãn chu kỳ gọi API tới 15 phút và báo 1 tin cho đến khi hết lỗi (contracts/notifications.md), trong `src/ezviz_monitor/monitor/scheduler.py`
- [X] T065 [US3] Trong `run`: đăng ký job poll sự kiện (với `skip_on_wake`, T031), job online/offline và job xả tin đã gộp (job `flush_outbox` đã có từ T037), trong `src/ezviz_monitor/cli.py`

**Checkpoint**: US1, US2, US3 cùng chạy được. Đây là MVP (plan.md › Thứ tự thực hiện, bước 3).

---

## Phase 6: User Story 6 - Thư mục dữ liệu sẵn sàng cho ChatGPT (Priority: P1)

**Goal**: `data/` luôn đúng cấu trúc, có `README_for_ChatGPT.md`, tự dọn dữ liệu cũ, và có lệnh kiểm tra.

**Independent Test**: spec.md › User Story 6 › Independent Test; kịch bản US6 trong quickstart.md.

### Tests for User Story 6

- [X] T066 [P] [US6] Unit test dọn dữ liệu: dòng và file quá `retention_days` bị xoá cùng nhau; dòng còn hạn giữ nguyên thứ tự; file mới được thay bằng `os.replace`; sau khi dọn không có dòng nào trỏ tới file không tồn tại (FR-020), trong `tests/unit/test_retention.py`
- [X] T067 [P] [US6] Unit test `validate-data`: phát hiện dòng JSON hỏng, thiếu trường bắt buộc, enum sai, `*_status: "ok"` mà file không tồn tại, file JPG/MP4 không có dòng nào hoặc có hai `id` khác nhau cùng trỏ tới; xét theo dòng cuối của mỗi `id` (SC-004), trong `tests/unit/test_validate_data.py`
- [X] T068 [P] [US6] Integration test quét secret (SC-007): chạy các luồng đã có (bắt kịp, poll, `test-notify`) với secret giả, rồi tìm mọi giá trị secret trong `data/`, thư mục log và nội dung tin đã gửi; kỳ vọng không có kết quả, trong `tests/integration/test_secret_scan.py`

### Implementation for User Story 6

- [X] T069 [P] [US6] Sinh `README_for_ChatGPT.md` theo mẫu ở contracts/data-folder.md: điền giờ mở cửa, múi giờ, camera cửa và `Camera.door_description` (data-model.md), các camera khác; ghi bằng file tạm rồi `os.replace` mỗi khi `run` khởi động (FR-028), trong `src/ezviz_monitor/monitor/daily.py`
- [X] T070 [P] [US6] `rewrite(keep)` cho `events.jsonl` (R10): giữ khoá ghi, ghi các dòng được giữ ra file tạm cùng thư mục, `fsync`, `os.replace`, dựng lại chỉ mục `id`, trong `src/ezviz_monitor/store/events_log.py`
- [X] T071 [US6] `validate(data_dir)` theo "Quy tắc kiểm tra" ở data-model.md §4: đọc trường bắt buộc và enum từ file schema trong package (T006), không dùng thư viện ngoài lúc chạy; kiểm tra file tồn tại theo dòng cuối của mỗi `id`, mỗi file JPG/MP4 có đúng 1 dòng trỏ tới; bỏ qua `.heartbeat` và `*.part`; báo lỗi kèm số dòng (SC-004), trong `src/ezviz_monitor/store/events_log.py`
- [X] T072 [US6] Dọn dữ liệu hằng ngày theo `Config.retention_days` (data-model.md): gọi `rewrite()` bỏ các dòng có `Record.date` quá hạn, xong mới xoá ảnh và clip quá hạn; chạy trong luồng scheduler để không đụng việc ghi thêm (FR-020), trong `src/ezviz_monitor/monitor/retention.py`
- [X] T073 [US6] Lệnh `cleanup [--dry-run]` (`--dry-run` chỉ đọc; chạy thật thì cần lock, nếu tiến trình nền đang chạy thì báo nó tự dọn mỗi ngày và thoát mã 4) và `validate-data` (chỉ đọc, chạy được khi tiến trình nền đang chạy); trong `run`: sinh README lúc khởi động và đăng ký job dọn dữ liệu (FR-019, FR-020), trong `src/ezviz_monitor/cli.py`

**Checkpoint**: `uv run ezviz-monitor validate-data` đạt trên dữ liệu thật của US2/US3; test quét secret đạt.

---

## Phase 7: User Story 7 - Dữ liệu khung giờ 6:00–12:00 để đếm khách vào quán (Priority: P1, thử nghiệm)

**Goal**: Sau giờ mở cửa, cắt clip ngắn quanh mỗi lần có người ở camera cửa, ghi `coverage`, và gửi 1 tin tổng kết. Không lấy được video thì dùng ảnh làm dự phòng và nói rõ lý do.

**Independent Test**: spec.md › User Story 7 › Independent Test; kịch bản US7 trong quickstart.md.

**⚠️ Cổng S0-4 (research.md R7)**: nếu T049 cho thấy S0-4 không đạt, làm T076 và T080–T083 với `clips.enabled = false` (dự phòng, `coverage`, tổng kết). Hỏi người dùng trước khi làm T074, T075, T077–T079 (phần ghi clip).

### Tests for User Story 7

- [ ] T074 [P] [US7] Unit test thuật toán ở data-model.md §6 (`ClipWindow`): kiểm tra hai bất biến ở đó, việc gộp cửa sổ gần nhau (với mốc mặc định, hai lần phát hiện cách nhau 24 giây chung một clip, 26 giây thì tách), việc cắt mép theo khung giờ, và khi đã có clip cho một số khoảng thì chỉ trả về phần chưa phủ, không chồng nhau (SC-010, FR-030a, FR-031), trong `tests/unit/test_clip_windows.py`
- [ ] T075 [P] [US7] Integration test ghi clip: tạo video HLS mẫu bằng `ffmpeg -f lavfi` trong thư mục tạm, `live_address` giả trả về đường dẫn đó; 40 lần phát hiện → các file MP4 720p/10 fps không tiếng, tên theo giờ bắt đầu; mỗi clip 1 dòng `video_clip` có `alarm_ids`; file nguồn bị xoá; `coverage` đếm đúng số clip; tin tổng kết gửi sau khi cắt xong (US7 kịch bản 3, FR-031, FR-040), trong `tests/integration/test_clips.py`
- [ ] T076 [P] [US7] Integration test job buổi sáng: chưa tới `open_end` + `daily_job_delay_minutes` thì chưa chạy; `clips.enabled = false` → không có clip, `clip_fallback_reason` có giá trị, tin tổng kết có cảnh báo (FR-032); Mac mở lúc 14:00 sau một buổi sáng tắt máy → `gaps` có `mac_off_no_snapshots`; chạy lại `clips --date` → thêm 1 dòng `coverage` cùng `id`, không clip trùng, không gửi lại tổng kết; ngày trước ngày chạy lần đầu không được xử lý; ngày `partial` được thử lại tối đa 3 lần, cách nhau 30 phút; ngày còn `running` lúc khởi động tính là một lượt thất bại (US7 kịch bản 2, 4; FR-040), trong `tests/integration/test_daily_job.py`

### Implementation for User Story 7

- [ ] T077 [US7] Tính cửa sổ clip theo data-model.md §6 (`ClipWindow`) với `Config.clips.pre_seconds`, `Config.clips.post_seconds`, `Config.clips.merge_gap_seconds`, `Config.clips.max_seconds` (data-model.md); khi chạy lại hoặc thử lại thì trừ các khoảng đã có clip `ok` của ngày đó, chỉ cắt phần chưa được phủ (data-model.md §6) (FR-030, FR-030a, FR-031), trong `src/ezviz_monitor/monitor/clips.py`
- [ ] T078 [US7] Lấy và ghi một clip (R7): `live_address` thử HLS rồi FLV, `type=2`, hoặc `type=3` nếu `cloudStatus = 1`; `ffmpeg` ghi đúng thời lượng rồi nén theo lệnh ở research.md R7, dùng `Config.clips.height` và `Config.clips.fps`, ra `.part` rồi `os.replace`; xoá file nguồn theo `Config.clips.keep_source`; số clip chạy cùng lúc theo `Config.clips.max_concurrent` (data-model.md) (FR-029), trong `src/ezviz_monitor/monitor/clips.py`
- [ ] T079 [US7] Bản ghi clip (FR-031): `Record.id` = `clip-<camera>-<YYYYMMDD-HHMMSS>`; điền `Record.clip`, `Record.clip_start`, `Record.clip_end`, `Record.duration_s`, `Record.alarm_ids`, `Record.clip_status`, `Record.source` = `daily_job` (data-model.md); khi chạy lại thì bỏ qua clip mà dòng cuối đã là `ok`; lỗi thì ghi `clip_status: "failed"` và `clip: null`, trong `src/ezviz_monitor/monitor/clips.py`
- [ ] T080 [US7] Job buổi sáng chạy ở luồng riêng để không chặn việc poll (R12): mỗi tick tìm các ngày trong 7 ngày gần nhất, không sớm hơn `meta.first_run_date` (data-model.md), mà `daily_job_due` đúng và việc cắt clip chưa xong; ngày `partial` được thử lại khi `day_job.attempts` < 3 và đã tới `day_job.next_attempt_at` (data-model.md), các lượt cách nhau 30 phút; lúc tiến trình khởi động, ngày còn `running` (tiến trình trước bị dừng giữa chừng) tính là một lượt thất bại; lấy sự kiện "người" (`is_person`) của camera cửa trong khung giờ từ `read_latest()`; `Config.clips.enabled` tắt hoặc lấy video thất bại → dùng dự phòng; ghi `day_job.clips_status`, `day_job.clips_total`, `day_job.clips_done`, `day_job.fallback_reason` (data-model.md) (FR-029, FR-032, FR-040), trong `src/ezviz_monitor/monitor/daily.py`
- [ ] T081 [US7] Bản ghi `coverage` mỗi ngày (FR-027, FR-031): `Record.id` = `coverage-<YYYY-MM-DD>-<camera>`; điền `Record.open_start`, `Record.open_end`, `Record.events_count`, `Record.person_events_count`, `Record.clips_count`, `Record.clips_total_s`, `Record.scheduled_count`, `Record.gaps`, `Record.clip_fallback_reason` (data-model.md); lý do trong `gaps` lấy từ enum `gaps[].reason` của contracts/events-jsonl.schema.json: khoảng dài hơn 2 lần chu kỳ chụp của camera cửa mà không có ảnh `scheduled` → `mac_off_no_snapshots`, camera offline theo bản ghi `status` → `camera_offline`, ngoài giới hạn lưu của cloud → `beyond_cloud_retention`, không lấy được video → `playback_unavailable`; chạy lại thì append dòng mới cùng `id`; đặt `day_job.coverage_written` (data-model.md), trong `src/ezviz_monitor/monitor/daily.py`
- [ ] T082 [US7] Tin tổng kết buổi sáng (FR-040): gửi khi cắt clip xong, hoặc sau 30 phút với số liệu hiện có và số clip còn lại, theo mẫu ở contracts/notifications.md; gồm số lần phát hiện người, số clip, khoảng thiếu dữ liệu, camera từng offline, cảnh báo dự phòng (FR-032); ghi `day_job.summary_sent_at` (data-model.md) và không gửi lại, trong `src/ezviz_monitor/monitor/daily.py`
- [ ] T083 [US7] Lệnh `clips [--date] [--camera]`: không có tiến trình nền thì chạy ngay và giữ lock; đang có thì đặt lại `day_job.clips_status` và `day_job.attempts` của ngày đó để tiến trình nền làm ở tick sau; trong `run`: khởi động luồng job buổi sáng; `status` hiện tiến độ clip, trong `src/ezviz_monitor/cli.py`

**Checkpoint**: Kịch bản US7 trong quickstart.md đạt, hoặc chạy đúng ở chế độ dự phòng nếu S0-4 không đạt.

---

## Phase 8: User Story 4 - Ảnh định kỳ trong giờ mở cửa (Priority: P2)

**Goal**: Trong giờ mở cửa, chụp ảnh định kỳ từ mỗi camera; camera cửa chụp dày hơn. Ngoài giờ không chụp.

**Independent Test**: spec.md › User Story 4 › Independent Test; kịch bản US4 trong quickstart.md.

### Tests for User Story 4

- [ ] T084 [P] [US4] Integration test với `FakeClock`: 08:00–09:00 → camera cửa khoảng 60 ảnh và camera khác khoảng 4 ảnh `scheduled` (lệch ±1); 13:00–14:00 → không có ảnh nào; camera offline → bỏ qua, có 1 bản ghi `status` `capture_skipped`, không có thông báo (US4 kịch bản 1–3), trong `tests/integration/test_snapshots.py`

### Implementation for User Story 4

- [ ] T085 [US4] Job ảnh định kỳ (R6): chỉ chạy khi `window_for(now)` là `customer_count`; chu kỳ `Config.schedule.snapshot_minutes`, riêng camera cửa dùng `Config.schedule.door_snapshot_seconds` (data-model.md); hai lần chụp của cùng camera cách nhau ít nhất 4 giây; `capture` → tải `picUrl` ngay → lưu → bản ghi `scheduled` với `abnormal: false`, `source: "live"`, `camera_online` từ `camera_state.online` (FR-010, FR-026), trong `src/ezviz_monitor/monitor/snapshots.py`
- [ ] T086 [US4] Bỏ qua camera có `camera_state.online` là offline (data-model.md; nếu chưa làm US3 thì dựa vào lỗi `20007`): ghi 1 bản ghi `status` `capture_skipped` cho mỗi đợt offline, không thông báo. Lỗi `60017`/`20008` → ghi log, thử lại ở lượt sau (FR-011, US4 kịch bản 3), trong `src/ezviz_monitor/monitor/snapshots.py`
- [ ] T087 [US4] Trong `run`: đăng ký job ảnh định kỳ, trong `src/ezviz_monitor/cli.py`

**Checkpoint**: Kịch bản US4 trong quickstart.md đạt.

---

## Phase 9: User Story 5 - Kiểm tra sức khoẻ camera và thẻ nhớ (Priority: P2)

**Goal**: Biết thẻ nhớ từng camera có hoạt động không, được báo khi thẻ lỗi hoặc ổ đĩa Mac sắp đầy, và xem được trạng thái đầy đủ bằng một lệnh.

**Independent Test**: spec.md › User Story 5 › Independent Test; kịch bản US5 trong quickstart.md.

### Tests for User Story 5

- [ ] T088 [P] [US5] Integration test: `diskNum = 0` → bản ghi `no_sd` và 1 thông báo; `diskState` có ký tự khác `0` → `sd_error`; trở lại bình thường → `sd_ok`; ngoài giờ `no_sd` và `sd_error` có `abnormal: true`, `sd_ok` có `abnormal: false` (FR-039); không báo lặp giữa các lần kiểm tra; ổ đĩa trống dưới ngưỡng → tối đa 1 tin mỗi ngày (US5 kịch bản 2), trong `tests/integration/test_sd_health.py`

### Implementation for User Story 5

- [ ] T089 [US5] Kiểm tra thẻ nhớ (R4): khi `run` khởi động và mỗi `Config.schedule.sd_check_hours`; đọc `diskNum`/`diskState` từ `device_status`, cập nhật `camera_state.disk_num`, `camera_state.disk_state`, `camera_state.disk_ok`, `camera_state.last_sd_check_at` (data-model.md); khi đổi trạng thái thì ghi bản ghi `status` với `Record.status_kind` và `Record.abnormal` (data-model.md §4), rồi gửi 1 thông báo nếu thẻ lỗi hoặc không có thẻ (FR-013, FR-014, FR-039), trong `src/ezviz_monitor/monitor/health.py`
- [ ] T090 [US5] Cảnh báo ổ đĩa sắp đầy theo `Config.disk.min_free_gb` (data-model.md), tối đa 1 tin mỗi ngày (FR-014, edge case "Ổ đĩa sắp đầy"), trong `src/ezviz_monitor/monitor/health.py`
- [ ] T091 [US5] `status [--json]` đầy đủ theo ví dụ ở contracts/cli.md: mỗi camera online, lần cuối online, thẻ nhớ (dung lượng ghi "không có dữ liệu" vì API không trả, R4); số tin Telegram chờ gửi; số liệu hôm nay; tiến độ clip; dung lượng trống. Trong `run`: đăng ký job thẻ nhớ và ổ đĩa (FR-005, US5 kịch bản 1), trong `src/ezviz_monitor/cli.py`

**Checkpoint**: Mọi user story chạy được.

---

## Phase 10: Polish & Cross-Cutting Concerns

**Purpose**: Hoàn thiện tài liệu, rà bảo mật, chạy toàn bộ test và kiểm chứng với camera thật.

- [ ] T092 [P] Cập nhật hướng dẫn với kết quả Spike S0 (mã "phát hiện người", clip bật hay tắt, giới hạn gói miễn phí) và mục hỏi đáp cho các lỗi đã gặp, trong `docs/huong-dan-thiet-lap.md`
- [ ] T093 Rà bảo mật theo FR-022 và SC-007: xem mọi `print`, lời gọi log, nội dung tin nhắn và trường `events.jsonl` có thể chứa secret hoặc URL có token; mở rộng `tests/integration/test_secret_scan.py` để chạy thêm `setup`, `alarms --raw` và tin tổng kết với secret giả, trong `src/ezviz_monitor/`
- [ ] T094 Chạy toàn bộ `uv run pytest`; mọi test unit, contract và integration đều đạt (quickstart.md › Kiểm thử tự động), trong `tests/`
- [ ] T095 ⚠️ Cần người dùng và camera thật: chạy các kịch bản US1–US7 trong quickstart.md, ghi đạt/không đạt và số đo cho SC-001, SC-002, SC-005, SC-006, SC-010, SC-011, trong `specs/001-ezviz-monitor-export/checklists/validation.md`
- [ ] T096 ⚠️ Cần người dùng: theo dõi 7 ngày xem tool có tự chạy lại sau mỗi lần khởi động lại Mac không (SC-008), và so số khách ChatGPT đếm với số đếm tay trong 3 buổi sáng có clip (SC-009); ghi kết quả, trong `specs/001-ezviz-monitor-export/checklists/validation.md`
- [ ] T097 [P] Cập nhật `README.md` theo code thật: phần cài đặt và sử dụng lấy từ contracts/cli.md và quickstart.md, bỏ các ghi chú "dự kiến" và "chưa có code", trong `README.md`

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: không phụ thuộc gì, làm ngay được. T007 cần T001 và T002.
- **Foundational (Phase 2)**: sau Setup; chặn mọi user story. Thứ tự trong phase: T008–T009 → T010–T019 → T020 → T021–T031 → T032–T037.
- **User Stories (Phase 3–9)**: đều sau Foundational.
- **Polish (Phase 10)**: sau các story muốn giao. T095–T096 cần người dùng.

### User Story Dependencies

- **US1 (P1)**: sau Phase 2. T049 cần `.env` thật của người dùng.
- **US2 (P1)**: sau Phase 2. Cần `config.toml`: tạo bằng US1, hoặc copy `config.example.toml` rồi sửa tay.
- **US3 (P1)**: sau Phase 2. Sửa chung `monitor/alarms.py` với US2; nếu làm cả hai thì làm T053–T055 trước T062–T063.
- **US6 (P1)**: sau Phase 2. Độc lập với các story khác.
- **US7 (P1, thử nghiệm)**: sau Phase 2 và T049 (kết quả S0-4). Sửa chung `monitor/daily.py` với US6 (T069). Có US4 thì `gaps` chính xác hơn, nhưng không bắt buộc.
- **US4 (P2)**: sau Phase 2. Có US3 (T061) thì biết camera offline trước khi chụp; không có thì dựa vào lỗi `20007`.
- **US5 (P2)**: sau Phase 2. Sửa chung `monitor/health.py` với US3 (T061).
- **`src/ezviz_monitor/cli.py`**: mỗi story thêm lệnh hoặc đăng ký job vào cùng file, nên T037, T047, T048, T056, T065, T073, T083, T087, T091 làm tuần tự.

### Within Each User Story

- Test viết trước và phải FAIL trước khi làm phần code.
- Module nghiệp vụ làm trước; đăng ký job trong `cli.py` làm sau cùng.
- Xong story thì chạy kịch bản tương ứng trong quickstart.md trước khi sang story khác.

### Parallel Opportunities

- Setup: T002–T006.
- Phase 2: T008–T009; sau đó T010–T019; sau T020 thì T021–T031.
- Sau Phase 2: US1, US2 và US6 làm song song được (khác file). US3 song song được với US1 và US6.
- Trong mỗi story: các task test có [P] chạy song song; các task code có [P] nằm ở file khác nhau.

---

## Parallel Example: Phase 2 (Foundational)

```bash
# Sau T020 (clock.py), chạy song song các module lõi:
Task: "T021 Đọc và kiểm tra cấu hình trong src/ezviz_monitor/config.py"
Task: "T022 Log xoay vòng và che secret trong src/ezviz_monitor/logging_setup.py"
Task: "T025 State DB SQLite trong src/ezviz_monitor/store/state.py"
Task: "T026 Ghi events.jsonl trong src/ezviz_monitor/store/events_log.py"
Task: "T027 Lưu file media trong src/ezviz_monitor/store/media.py"
```

## Parallel Example: User Story 1

```bash
Task: "T038 Integration test setup trong tests/integration/test_setup_wizard.py"
Task: "T039 Unit test plist trong tests/unit/test_launchd.py"
Task: "T040 Hướng dẫn thiết lập trong docs/huong-dan-thiet-lap.md"
Task: "T041 LaunchAgent trong src/ezviz_monitor/launchd.py"
```

## Parallel Example: User Story 2

```bash
Task: "T050 Integration test bắt kịp trong tests/integration/test_catchup.py"
Task: "T051 Integration test khởi động lại 10 lần trong tests/integration/test_restart_dedupe.py"
Task: "T052 Integration test khối lượng trong tests/integration/test_catchup_volume.py"
```

## Parallel Example: User Story 3

```bash
Task: "T060 Gộp tin trong src/ezviz_monitor/notify/dispatcher.py"
Task: "T061 Online/offline trong src/ezviz_monitor/monitor/health.py"
Task: "T062 Job poll sự kiện trong src/ezviz_monitor/monitor/alarms.py"
Task: "T064 Báo lỗi xác thực và giới hạn gọi trong src/ezviz_monitor/monitor/scheduler.py"
```

## Parallel Example: User Story 6

```bash
Task: "T069 Sinh README_for_ChatGPT.md trong src/ezviz_monitor/monitor/daily.py"
Task: "T070 rewrite() trong src/ezviz_monitor/store/events_log.py"
```

## Parallel Example: User Story 7

```bash
Task: "T074 Unit test cửa sổ clip trong tests/unit/test_clip_windows.py"
Task: "T075 Integration test ghi clip trong tests/integration/test_clips.py"
Task: "T076 Integration test job buổi sáng trong tests/integration/test_daily_job.py"
```

## Parallel Example: User Story 4 và User Story 5

```bash
# Hai story P2 làm song song được (khác file), trừ bước đăng ký job trong cli.py:
Task: "T085 Job ảnh định kỳ trong src/ezviz_monitor/monitor/snapshots.py"
Task: "T089 Kiểm tra thẻ nhớ trong src/ezviz_monitor/monitor/health.py"
```

---

## Implementation Strategy

### MVP First (US1 + US2 + US3)

1. Làm Phase 1 (Setup) và Phase 2 (Foundational).
2. Làm US1, rồi chạy Spike S0 (T049) càng sớm càng tốt để biết S0-4.
3. Làm US2 và US3.
4. **DỪNG và KIỂM CHỨNG**: chạy kịch bản US1–US3 trong quickstart.md với camera thật.
5. Cài cho người dùng dùng thật (`setup` → tự chạy).

US1 riêng lẻ chưa giám sát gì, nên MVP gồm cả US2 và US3 (plan.md › Thứ tự thực hiện, bước 3).

### Incremental Delivery

1. Setup + Foundational → nền sẵn sàng.
2. US1 + US2 + US3 → kiểm chứng → dùng thật (MVP).
3. US6 → dữ liệu đưa thẳng cho ChatGPT, có `validate-data` và tự dọn.
4. US7 → clip đếm khách, theo cổng S0-4.
5. US4 → ảnh định kỳ trong giờ mở cửa.
6. US5 → thẻ nhớ, ổ đĩa, `status` đầy đủ.
7. Polish → kiểm chứng 7 ngày và 3 buổi sáng.

### Cổng S0-4 cho US7

- **S0-4 đạt**: đặt `clips.enabled = true` mặc định và làm đủ Phase 7.
- **S0-4 không đạt**: giữ `clips.enabled = false`, làm phần dự phòng (T076, T080–T083), và hỏi người dùng có muốn phương án ghi live stream không (research.md R7) trước khi làm phần ghi clip.

---

## Notes

- [P] = khác file, không phụ thuộc task chưa xong.
- [Story] ánh xạ task về user story để truy vết.
- Không test nào gọi API thật; API thật chỉ dùng trong T049, T095, T096.
- Không in và không log secret. Secret chỉ hiện dạng `****abcd`.
- Bản sao schema `src/ezviz_monitor/store/events-jsonl.schema.json` giúp `validate-data` chạy mà không cần thêm thư viện. T016 kiểm tra bản sao giống hệt contracts.
- Heartbeat nằm ở `<data_dir>/.heartbeat` (plan.md, research.md R9), vì chỉ file trong `data/` mới chứng minh được tiến trình nền ghi được vào `~/Documents`.
- Dự án đã là git repo, có remote trên GitHub. T003 xong lúc khởi tạo repo, vì `.gitignore` phải có trước commit đầu tiên.
