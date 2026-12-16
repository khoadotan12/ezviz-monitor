# Implementation Plan: EZVIZ Monitor — thu thập dữ liệu camera cho phân tích AI

**Branch**: `001-ezviz-monitor-export` | **Date**: 2026-12-15 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/001-ezviz-monitor-export/spec.md`

## Summary

Tool Python chạy nền trên macOS bằng LaunchAgent. Tool tự chạy khi đăng nhập, tự khởi động lại khi lỗi, và chỉ chạy khi Mac mở. Dữ liệu lấy từ **EZVIZ Open Platform API** (cloud) cho các camera người dùng chọn trong tài khoản. Tool chạy theo **hai chế độ**:

- **Giờ mở cửa** (mặc định 06:00–12:00):
  - Ghi sự kiện, ảnh định kỳ và **clip ngắn quanh mỗi lần có người** ở camera cửa, để ChatGPT thống kê khách.
  - Không báo từng lượt khách. Hết giờ 15 phút thì cắt clip, xong thì gửi 1 tin tổng kết.
- **Ngoài giờ**:
  - Mọi phát hiện người hoặc chuyển động đều là bất thường.
  - Tool lưu ảnh và metadata, rồi báo ngay qua **macOS và Telegram**.

**Giờ nào cũng làm**:
- Theo dõi camera online/offline và thẻ nhớ.
- Bắt kịp sự kiện xảy ra lúc Mac tắt (tối đa 7 ngày).

**Thư mục dữ liệu** `data/` có `snapshots/`, `clips/`, `events.jsonl` và `README_for_ChatGPT.md`, đưa thẳng cho ChatGPT được. State vận hành và token nằm ngoài thư mục này.

**Rủi ro lớn nhất**: chưa biết EZVIZ có cho lấy video thẻ nhớ qua stream HLS/FLV mà ffmpeg đọc được không. Vì vậy **Spike S0** chạy đầu tiên với token thật. Nếu thất bại, tính năng clip tự tắt và tool dùng dữ liệu dự phòng (FR-032). Chi tiết ở [research.md](research.md).

## Technical Context

**Language/Version**: Python 3.11 (quản lý bằng `uv`)

**Primary Dependencies**:
- `httpx`: gọi EZVIZ API và Telegram Bot API.
- `python-dotenv`: đọc `.env`.
- `tomli-w`: lệnh thiết lập ghi `config.toml`. Đọc file dùng `tomllib` có sẵn.
- Công cụ ngoài: `ffmpeg` (Homebrew, đã có), `osascript`, `launchctl`.

**Storage**:
- Thư mục dữ liệu `data/`: file JPG/MP4 và `events.jsonl`.
- State: SQLite (`sqlite3` có sẵn) ở `~/Library/Application Support/ezviz-monitor/state.db`.

**Testing**: `pytest` + `respx` (giả lập HTTP). Đồng hồ truyền vào để test. Video mẫu tạo bằng `ffmpeg -f lavfi`.

**Target Platform**: macOS (Apple Silicon). Máy hiện tại chạy macOS 27.2; tool không dùng API riêng của phiên bản nào.

**Project Type**: CLI kèm tiến trình nền (một package Python)

**Performance Goals**:
- Bắt kịp ≤ 200 sự kiện trong ≤ 5 phút (SC-001).
- Báo bất thường trong ≤ 2 phút: poll mỗi 60 giây (SC-002).
- Clip buổi sáng có sẵn trong ≤ 30 phút kể từ lúc bắt đầu xử lý (`open_end` + 15 phút), với ngày ≤ 80 clip (SC-010).

**Constraints**:
- Không có quota công bố, nên lịch gọi API phải tiết kiệm và có backoff.
- Gói developer miễn phí: 3 kênh đồng thời, 1 Mbps.
- Ảnh chụp cách nhau ≥ 4 giây mỗi camera.
- Sự kiện trên cloud chỉ còn 7 ngày.
- Camera được theo dõi phải tắt mã hoá video; tool không giải mã ảnh hay video.
- Secret không bao giờ xuất hiện trong `data/` hay log.
- Mac có thể ngủ hoặc mất mạng bất cứ lúc nào.

**Scale/Scope**:
- 1 người dùng, 1 Mac, thường 2 camera, cấu hình được tới khoảng 10 camera.
- Ước lượng hàng trăm sự kiện và clip mỗi ngày, dữ liệu giữ 30 ngày (vài GB).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

`.specify/memory/constitution.md` vẫn là template, chưa có nguyên tắc nào được thông qua, nên không có cổng chính thức. Plan tự áp các nguyên tắc rút ra từ spec, và nên chốt thành constitution bằng `/speckit-constitution` nếu muốn:

| Nguyên tắc (từ spec) | Trước thiết kế | Sau thiết kế |
|----------------------|----------------|--------------|
| Secret chỉ ở `.env`, không vào log, thông báo hay `data/` (FR-022, SC-007) | ✅ | ✅ Token trong state DB ngoài `data/`; log có filter che secret; test quét secret |
| Định dạng đầu ra cho ChatGPT là hợp đồng, không được tuỳ tiện đổi (FR-017/018) | ✅ | ✅ Có JSON Schema ở [contracts/events-jsonl.schema.json](contracts/events-jsonl.schema.json) |
| Chạy cục bộ, không cần server 24/7 | ✅ | ✅ LaunchAgent; mọi thứ nằm trên Mac |
| Ít phụ thuộc, dễ bảo trì | ✅ | ✅ 3 thư viện chạy; không framework |
| Mỗi user story test độc lập được | ✅ | ✅ Có kịch bản riêng trong [quickstart.md](quickstart.md) |

**Kết quả**: PASS. Không có vi phạm cần ghi vào Complexity Tracking.

## Project Structure

### Documentation (this feature)

```text
specs/001-ezviz-monitor-export/
├── spec.md
├── plan.md              # file này
├── research.md          # Phase 0
├── data-model.md        # Phase 1
├── quickstart.md        # Phase 1
├── contracts/           # Phase 1
│   ├── cli.md
│   ├── config.md
│   ├── data-folder.md
│   ├── events-jsonl.schema.json
│   ├── ezviz-api.md
│   └── notifications.md
├── checklists/
│   ├── requirements.md
│   └── validation.md    # kết quả kiểm chứng với camera thật
└── tasks.md             # Phase 2 (/speckit-tasks)
```

### Source Code (repository root)

```text
ezviz-monitor/
├── README.md                   # giới thiệu dự án, cài đặt, sử dụng
├── pyproject.toml              # uv project, entry point "ezviz-monitor"
├── uv.lock
├── .python-version             # 3.11
├── .env.example                # biến secret, chú thích tiếng Việt (FR-034)
├── config.example.toml         # cấu hình thường (FR-036)
├── .gitignore                  # .env, config.toml, data/, .venv/
├── docs/
│   └── huong-dan-thiet-lap.md  # hướng dẫn tiếng Việt từng bước (FR-033)
├── src/ezviz_monitor/
│   ├── __main__.py
│   ├── cli.py                  # argparse: setup, run, status, start/stop/restart, install/uninstall,
│   │                           #   cameras, alarms, clips, probe-*, test-notify, cleanup, validate-data
│   ├── config.py               # đọc .env + config.toml, kiểm tra hợp lệ
│   ├── clock.py                # Clock truyền vào; giờ địa phương
│   ├── lock.py                 # fcntl lock: một tiến trình (FR-004)
│   ├── logging_setup.py        # log xoay vòng + filter che secret (R13)
│   ├── launchd.py              # tạo plist, bootstrap/bootout, kiểm tra quyền TCC
│   ├── setup_wizard.py         # lệnh thiết lập tương tác (US1)
│   ├── ezviz/
│   │   ├── client.py           # token/areaDomain, device, status, alarm, capture,
│   │   │                       #   encrypt/off, v2 live address
│   │   └── errors.py           # mã lỗi → exception + thông điệp tiếng Việt (FR-037)
│   ├── store/
│   │   ├── state.py            # SQLite: token, checkpoint, seen_alarm, camera_state, outbox, day_job, meta
│   │   ├── events_log.py       # ghi events.jsonl, sửa dòng ghi dở, dọn dữ liệu
│   │   ├── media.py            # đặt tên file, tải ảnh, ghi file tạm rồi rename
│   │   └── events-jsonl.schema.json  # bản sao schema để validate-data không cần thêm thư viện
│   ├── monitor/
│   │   ├── modes.py            # giờ mở cửa / ngoài giờ theo giờ sự kiện (R12)
│   │   ├── scheduler.py        # vòng lặp tick, job đến hạn, backoff
│   │   ├── alarms.py           # bắt kịp + poll, khử trùng, lưu, phân loại bất thường
│   │   ├── health.py           # online/offline, thẻ nhớ, ổ đĩa
│   │   ├── snapshots.py        # ảnh định kỳ trong giờ mở cửa
│   │   ├── clips.py            # tính cửa sổ clip, lấy stream phát lại, ffmpeg (thử nghiệm)
│   │   ├── daily.py            # coverage, tin tổng kết, README_for_ChatGPT.md
│   │   └── retention.py        # dọn dữ liệu quá hạn
│   └── notify/
│       ├── macos.py
│       ├── telegram.py
│       └── dispatcher.py       # gửi 2 kênh, gộp tin, outbox thử lại
├── tests/
│   ├── conftest.py             # fixture dùng chung: đồng hồ giả, thư mục tạm
│   ├── fixtures/ezviz/         # phản hồi API EZVIZ mẫu
│   ├── unit/                   # modes, cửa sổ clip, đặt tên, JSONL, che secret, config
│   ├── contract/               # parse phản hồi EZVIZ/Telegram mẫu; schema events.jsonl
│   └── integration/            # bắt kịp, ngoài giờ, tổng kết, clip với video mẫu
└── data/                       # tạo khi chạy; KHÔNG commit (FR-023)
    ├── snapshots/<camera>/YYYY-MM-DD_HH-MM-SS.jpg
    ├── clips/<camera>/YYYY-MM-DD_HH-MM-SS.mp4
    ├── events.jsonl
    ├── .heartbeat              # tiến trình nền ghi mỗi phút; install dùng để kiểm tra quyền ghi (R9)
    └── README_for_ChatGPT.md
```

Ngoài thư mục dự án:
- `~/Library/Application Support/ezviz-monitor/`: `state.db`, file lock. Heartbeat nằm trong `data/` (xem cây ở trên), vì chỉ file trong `data/` mới chứng minh tiến trình nền ghi được vào `~/Documents`.
- `~/Library/Logs/ezviz-monitor/`: log.
- `~/Library/LaunchAgents/com.local.ezviz-monitor.plist`.

**Structure Decision**: Một package Python (`src/ezviz_monitor`) chia theo vai trò: lấy dữ liệu (`ezviz/`), lưu (`store/`), nghiệp vụ (`monitor/`), báo (`notify/`). Thư mục dữ liệu nằm ở `data/` trong dự án, không phải gốc dự án, để người dùng kéo `data/` vào ChatGPT mà không kèm `.env` hay mã nguồn (R10). Spec Assumptions đã cập nhật theo.

## Thứ tự thực hiện đề xuất (gợi ý cho `/speckit-tasks`)

Thứ tự theo độ ưu tiên của user story (P1 trước, P2 sau), khớp với tasks.md:

1. **Nền**: pyproject, config, log che secret, `ezviz/client.py`, state DB, ghi `events.jsonl` (`store/events_log.py`), lưu file media (`store/media.py`), dispatcher thông báo (gửi Telegram ngay, vào outbox khi lỗi) và khung lệnh `run` (heartbeat, job `flush_outbox`). Mọi story đều cần các phần này.
2. **US1 (thiết lập)**, LaunchAgent và **Spike S0**: các lệnh `cameras`, `alarms --raw`, `probe-capture`, `probe-playback`. Kết quả spike quyết định cấu hình mặc định cho phần clip.
3. **US2 + US3**: bắt kịp (kể cả khi Mac thức dậy hoặc có mạng lại), poll, hai chế độ theo giờ, thông báo macOS + Telegram. Đây là MVP.
4. **US6**: `README_for_ChatGPT.md`, lệnh `validate-data`, dọn dữ liệu.
5. **US7**: coverage, tổng kết buổi sáng, clip (phần ghi clip chỉ làm khi S0-4 đạt).
6. **US4 + US5** (P2): ảnh định kỳ trong giờ mở cửa; sức khoẻ camera và thẻ nhớ.
7. **Hoàn thiện**: cập nhật README, kiểm chứng theo quickstart với camera thật.

## Complexity Tracking

Không có vi phạm. Một điểm cần giải thích: dữ liệu lưu ở **hai nơi**, `events.jsonl` và SQLite. JSONL là hợp đồng đầu ra cho ChatGPT. SQLite giữ state vận hành, gồm cả token (là secret), nên không được nằm trong `data/`. Gộp làm một thì vi phạm FR-022, hoặc làm khử trùng và checkpoint kém an toàn khi tiến trình bị tắt đột ngột.
