# Implementation Plan: Backend Swift cho EZVIZ Monitor

**Branch**: `feat/100-swift-backend` | **Date**: 2026-12-27 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/100-swift-backend/spec.md`

## Summary

Viết lại backend Python thành thư viện Swift `EZVIZBackend` và một file chạy `ezviz-backend`, nói đúng hợp đồng JSON Lines của 002 để giao diện không phải đổi. Làm theo 4 bước; mỗi bước có bộ mẫu chung chạy trên cả hai bản và một lệnh đối chiếu. App vẫn chạy Python cho tới khi chuyển hẳn ở 1.1.0.

## Technical Context

**Language/Version**: Swift 5.10+ (toolchain đang dùng 6.4.4); Python 3.11 giữ làm bản đối chứng.

**Primary Dependencies**: Foundation, SQLite3 của macOS; thông báo macOS vẫn qua `osascript` (R9). Không thêm thư viện ngoài (R2, R3).

**Storage**: Không đổi: `config.toml`, `.env`, `data/`, `state.db`.

**Testing**: `swift test` trong `macos/`; pytest cho bản Python; bộ mẫu chung `tests/shared/` chạy ở cả hai.

**Target Platform**: macOS 14+, Apple Silicon.

**Project Type**: desktop app + tiến trình con.

**Performance Goals**: `status` ≤ 1 giây với dữ liệu hiện có; giao diện giữ các mốc của 002 và 005.

**Constraints**: bước 1 chỉ đọc; không secret trong log/tham số; không ghép chuỗi lệnh shell; không hai backend trên cùng thư mục trạng thái.

**Scale/Scope**: 8.246 dòng Python, trong đó khoảng 1.350 dòng (CLI, setup, LaunchAgent) phần lớn không chuyển.

## Constitution Check

Constitution vẫn là template trống: không có cổng nào. Áp dụng các ràng buộc trong `CLAUDE.md` (secret, nhánh, version, email commit). Kiểm tra lại sau thiết kế: không đổi.

## Quyết định thay cho feature trước

| Của | Nội dung cũ | Từ feature này |
|-----|-------------|----------------|
| 002 D3 | Không viết lại phần kiểm tra cấu hình bằng Swift vì dễ lệch quy tắc | Viết lại, chống lệch bằng bộ mẫu chung (FR-S02, SC-S02) |
| 002 D5, FR-117 | Đóng gói Python trong app; giữ mọi lệnh CLI | Giữ tới hết bước 3; từ 1.1.0 app không kèm Python, CLI Python còn trong mã nguồn (FR-S16) |
| 006 | Test bản dịch chỉ đọc mã Python | Thêm test tương đương cho câu của bản Swift (FR-S04) |
| 003 | App gọi `python -m ezviz_monitor.playback …` | Cùng tham số, gọi `ezviz-backend playback …` |
| `CLAUDE.md` | Mỗi lần merge tăng số cuối | Nhánh này merge một lần, lên 1.1.0 theo yêu cầu người dùng (FR-S13) |

Các quyết định khác của 001–012 giữ nguyên.

## Project Structure

### Documentation (this feature)

```text
specs/100-swift-backend/
├── spec.md  plan.md  research.md  data-model.md  quickstart.md  tasks.md
├── analysis.md  parity-log.md
├── contracts/backend-cli.md   # lệnh của ezviz-backend
├── contracts/parity.md        # bộ mẫu chung và báo cáo đối chiếu
└── checklists/requirements.md
```

### Source Code (repository root)

```text
macos/
├── Package.swift                      # + EZVIZBackend, ezviz-backend, EZVIZBackendTests
├── Sources/EZVIZBackend/
│   ├── Config/                        # Toml, DotEnv, Config, ConfigParser, Paths        (bước 1)
│   ├── Store/                         # SQLite, StateReader, EventsReader, MediaScan     (bước 1)
│   ├── Ezviz/                         # EzvizClient, EzvizError, HTTP                    (bước 1)
│   ├── Status/                        # StatusBuilder                                    (bước 1)
│   ├── Support/                       # ShopTime, Redactor, JSONValue                    (bước 1)
│   ├── Monitor/  Notify/  Serve/      # lịch, ảnh, sự kiện, ngày nghỉ, dọn, IPC          (bước 2)
│   └── Playback/                      # tải tay, tự tải, clip                            (bước 3)
├── Sources/ezviz-backend/main.swift   # lệnh một lần + serve
└── Tests/EZVIZBackendTests/
tests/shared/config_cases.json         # bộ mẫu chung
tests/unit/test_shared_cases.py        # Python chạy bộ mẫu chung
scripts/compare_backends.py            # đối chiếu hai bản, che secret
src/ezviz_monitor/                     # giữ nguyên làm bản đối chứng tới hết 1.1.x
```

**Structure Decision**: thư viện riêng `EZVIZBackend`, không nhập vào `EZVIZMonitorCore`, để giao diện không phụ thuộc phần giám sát và test chạy độc lập.

## Các bước

1. **Đọc** (US1): `status --json`, `settings get`, `test-connection`; chỉ đọc. Mốc: SC-S01, SC-S02.
2. **Giám sát** (US2): `serve`, `settings set`, `telegram-link`, chuyển LaunchAgent, chụp, sự kiện, thông báo, ngày nghỉ, dọn. Chạy với thư mục riêng.
3. **Video** (US3): tải tay, tự tải, clip. Mốc: SC-S04.
4. **Chuyển** (US4): chọn backend bằng biến môi trường hoặc khoá ẩn trong UserDefaults (không có trên giao diện), giai đoạn B ba ngày (FR-S17), đóng gói không Python, 1.1.0. Mốc: SC-S03, SC-S06, SC-S07.

## Rủi ro

| Rủi ro | Cách giảm |
|--------|-----------|
| Lệch hành vi mà không ai thấy | Bộ mẫu chung, lệnh đối chiếu, giữ Python tới hết 1.1.x |
| Bản 1.0.x đổi trong lúc viết lại | FR-S14: ghi vào `tasks.md` mục "Thay đổi ở 1.0.x" |
| Quyền Documents: file chạy mới có chữ ký khác | `ezviz-backend` nằm trong bundle, là tiến trình con của app nên dùng quyền của app; kiểm ở bước 4 |
| `main` lên 1.0.13 trong lúc làm | Merge `main` vào nhánh này đều đặn; xung đột chỉ ở số version, lấy 1.1.0 lúc phát hành |
| Tải video là phần khó nhất | Làm sau cùng, so theo từng khung giờ ngoài giờ mở cửa |

## Complexity Tracking

Không có vi phạm cần giải trình.
