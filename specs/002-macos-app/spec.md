# Feature Specification: EZVIZ Monitor — app macOS có giao diện

**Feature Branch**: `feat/002-macos-app`
**Created**: 2026-12-16
**Status**: Draft
**Input**: Nâng cấp ezviz-monitor (feature 001) thành app macOS gốc (SwiftUI) có biểu tượng trên Dock, tự quản lý tiến trình giám sát thay cho LaunchAgent, có dashboard, thẻ camera, thư viện ảnh, cài đặt và nhật ký hoạt động; bổ sung ảnh chụp định kỳ còn thiếu.

Feature này **dựa trên** feature 001 (`specs/001-ezviz-monitor-export/`): giữ nguyên backend Python, cấu trúc `data/`, `events.jsonl`, `.env`, `config.toml` và các lệnh CLI. Mọi yêu cầu của 001 vẫn có hiệu lực trừ những chỗ feature này thay thế (cách chạy nền bằng LaunchAgent).

## Phạm vi

- **Trong phạm vi**: thu thập và quản lý dữ liệu camera; giao diện để chạy, xem và cấu hình.
- **Ngoài phạm vi**: phân tích ảnh bằng AI, nhận diện khuôn mặt, đếm khách, báo cáo kinh doanh (ChatGPT làm riêng); thay đổi mã hoá video hay cài đặt báo động của camera mà người dùng chưa đồng ý rõ ràng.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Mở app và bật/tắt giám sát không cần Terminal (Priority: P1) 🎯 MVP

Người dùng bấm đúp `EZVIZ Monitor.app`, thấy biểu tượng trên Dock, bấm **Bắt đầu giám sát**, và dừng hoặc khởi động lại bằng nút trong app. Đóng cửa sổ thì app vẫn còn trên Dock; Cmd+Q thì dừng giám sát rồi thoát, không để sót tiến trình nào.

**Independent Test**: bấm đúp app → Start → trạng thái "Đang chạy" → Stop → không còn tiến trình backend → Start lại → Cmd+Q → không còn tiến trình nào; mở lại app thì mọi cài đặt còn nguyên.

**Acceptance Scenarios**:

1. **Given** app đã được build, **When** bấm đúp trong Finder hoặc Applications, **Then** app mở với icon `assets/EZVIZ-Monitor.icns` trên Dock và cửa sổ chính.
2. **Given** giám sát đang dừng, **When** bấm Bắt đầu, **Then** trạng thái chuyển Đang khởi động → Đang chạy; lỗi thì chuyển Lỗi kèm thông báo rõ cách sửa.
3. **Given** đang chạy, **When** bấm Dừng, **Then** backend thoát êm trong ≤ 10 giây và không tự chạy lại.
4. **Given** đang chạy, **When** đóng cửa sổ, **Then** giám sát vẫn chạy; bấm icon trên Dock mở lại cửa sổ.
5. **Given** đang chạy, **When** Cmd+Q hoặc Quit từ Dock, **Then** backend dừng êm rồi app thoát; không còn tiến trình Python nào của app.
6. **Given** đang có một tiến trình giám sát khác (LaunchAgent cũ hoặc lệnh `run`), **When** bấm Bắt đầu, **Then** app không chạy trùng mà báo rõ và đề nghị chuyển đổi.

---

### User Story 2 - Chuyển đổi an toàn từ LaunchAgent cũ (Priority: P1)

Máy đang có LaunchAgent `com.local.ezviz-monitor` (KeepAlive) và app phụ `~/Applications/EZVIZ Monitor.app` do lệnh `setup` tạo. App mới phát hiện chúng và, khi người dùng đồng ý, gỡ LaunchAgent để nó không tranh chạy hoặc tự khởi động lại giám sát sau khi app thoát.

**Independent Test**: có LaunchAgent đang chạy → mở app → app hiện thông báo chuyển đổi → đồng ý → LaunchAgent không còn được nạp, plist được sao lưu ngoài `~/Library/LaunchAgents`, `.env`, `config.toml`, `data/` không đổi; Start trong app chạy bình thường.

**Acceptance Scenarios**:

1. **Given** có plist LaunchAgent, **When** mở app, **Then** app hiện banner "Đang dùng cách chạy nền cũ" kèm nút Chuyển đổi; không tự gỡ khi chưa được đồng ý.
2. **Given** người dùng bấm Chuyển đổi, **Then** LaunchAgent bị `bootout`, plist được chuyển vào thư mục sao lưu của app, app phụ cũ (nếu đúng là app phụ do tool tạo) bị gỡ; không file dữ liệu, cấu hình hay secret nào bị sửa.
3. **Given** đã chuyển đổi, **When** đăng xuất/đăng nhập lại hoặc thoát app, **Then** không còn tiến trình giám sát nào tự chạy (trừ khi bật "Mở khi đăng nhập" + "Bắt đầu giám sát khi mở app").

---

### User Story 3 - Dashboard và thẻ camera (Priority: P1)

Cửa sổ chính cho biết ngay tình trạng: đang chạy hay không, giờ mở cửa hay ngoài giờ, đồng bộ API lần cuối, ảnh tiếp theo, số ảnh và sự kiện hôm nay, dung lượng dữ liệu; mỗi camera một thẻ có ảnh mới nhất.

**Independent Test**: khi đang chạy, dashboard cập nhật trong ≤ 10 giây sau mỗi lần đồng bộ; mỗi thẻ camera hiện online/offline, ảnh mới nhất đúng tỉ lệ, giờ chụp gần nhất và lần chụp tới; Chụp ngay tạo được 1 ảnh mới kèm dòng `events.jsonl`.

**Acceptance Scenarios**:

1. Dashboard hiện: trạng thái (Đang chạy/Đã dừng/Đang khởi động/Lỗi), nút Bắt đầu/Dừng/Khởi động lại, chế độ (Giờ mở cửa/Ngoài giờ), thời gian đã chạy, lần đồng bộ API thành công gần nhất, lần chụp tới, tổng ảnh hôm nay, tổng sự kiện hôm nay, dung lượng dữ liệu.
2. Mỗi camera đã cấu hình có một thẻ: tên, model, chấm online/offline, ảnh mới nhất (tải nền, đúng tỉ lệ), giờ chụp thành công gần nhất, giờ chụp tới, nút Chụp ngay, nút Mở thư mục ảnh, công tắc bật/tắt theo dõi.
3. Bấm ảnh thu nhỏ mở xem ảnh lớn.
4. Khi giám sát đang dừng, dashboard vẫn hiện số liệu hôm nay và ảnh mới nhất từ `data/`.

---

### User Story 4 - Ảnh chụp định kỳ (Priority: P1)

Hoàn thành User Story 4 của feature 001 (chưa có job chụp định kỳ): trong giờ mở cửa, camera cửa chụp mỗi 60 giây, camera khác mỗi 15 phút; chu kỳ chỉnh được theo từng camera.

**Independent Test**: với đồng hồ giả trong giờ mở cửa, sau 1 giờ camera cửa có ~60 ảnh, camera khác 4 ảnh, mỗi ảnh có 1 dòng `type: "scheduled"`; ngoài giờ không có ảnh; camera offline bị bỏ qua; lỗi chụp/tải ghi rõ mà không làm dừng job.

**Acceptance Scenarios**:

1. **Given** 06:00–12:00 (giờ `Asia/Ho_Chi_Minh` theo `config.toml`), **Then** mỗi camera bật theo dõi được chụp theo chu kỳ của nó; ảnh lưu ở `data/snapshots/<camera>/YYYY-MM-DD_HH-MM-SS.jpg`; trùng tên thì thêm hậu tố `_2`.
2. Mỗi ảnh định kỳ thành công có đúng 1 dòng `type: "scheduled"`, `image_status: "ok"`.
3. Camera offline, bị giới hạn lượt gọi, chụp quá nhanh, tải lỗi, hoặc ổ đĩa còn dưới `disk.min_free_gb` → bỏ lượt đó, ghi nhật ký, chụp lại ở lượt sau; không dồn bù sau khi Mac thức dậy.
4. Chu kỳ tối thiểu 30 giây; 0 = tắt chụp định kỳ cho camera đó.

---

### User Story 5 - Thư viện ảnh (Priority: P2)

Xem lại ảnh theo ngày, camera, khoảng giờ; xem ảnh gốc; mở trong Finder; mượt với hàng nghìn ảnh.

**Acceptance Scenarios**:

1. Bộ lọc: ngày (date picker), camera, khoảng giờ.
2. Lưới ảnh thu nhỏ tải lười (chỉ tạo ảnh thu nhỏ khi ô hiện ra), không chặn giao diện với ≥ 5.000 ảnh/ngày.
3. Bấm ảnh mở xem kích thước gốc; có nút Mở trong Finder.

---

### User Story 6 - Cài đặt (Priority: P2)

Cửa sổ Settings gốc của macOS (Cmd+,) chỉnh các cấu hình thường dùng mà không cần sửa file.

**Acceptance Scenarios**:

1. Chọn camera theo dõi (danh sách lấy từ tài khoản), giờ mở cửa, chu kỳ chụp từng camera, thư mục dữ liệu, số ngày lưu, bật/tắt thông báo macOS, bật/tắt và kết nối Telegram, Mở khi đăng nhập, Bắt đầu giám sát khi mở app, nút Kiểm tra kết nối.
2. Mọi thay đổi được kiểm tra bằng đúng quy tắc của `config.toml` (feature 001) trước khi lưu; lưu không làm mất chú thích trong `config.toml`; giá trị sai bị từ chối kèm lý do.
3. Secret không bao giờ hiện ra: ô Telegram token chỉ cho nhập mới, hiển thị "đã đặt"; appKey/appSecret chỉ hiện 4 ký tự cuối.
4. Giữ endpoint EZVIZ trong `.env` (Việt Nam: `https://ivnopen.ezvizlife.com`).
5. Đang chạy mà lưu thay đổi cần khởi động lại → app khởi động lại backend.

---

### User Story 7 - Nhật ký hoạt động (Priority: P2)

Mục Activity liệt kê sự kiện kết nối camera, kết quả chụp ảnh, lỗi API và lần thử lại, vòng đời giám sát — mỗi dòng có giờ và mức độ, lời báo lỗi nói rõ cách xử lý; có nút Mở thư mục log.

---

### Edge Cases

- Thư mục dự án (chứa `config.toml`, `.env`) chưa được chọn hoặc đã bị di chuyển → app hướng dẫn chọn lại, không tự tạo secret.
- Backend chết bất thường → trạng thái Lỗi kèm dòng log cuối; không tự khởi động lại.
- App bị kill (không qua Cmd+Q) → backend tự thoát khi mất kết nối với app (EOF stdin / mất tiến trình cha).
- Mac ngủ/thức → backend bắt kịp như feature 001; ảnh định kỳ không chụp bù.
- File ảnh có trong `data/` nhưng không có dòng `events.jsonl` (đặt tay) → thư viện vẫn hiện; app không tự sửa dữ liệu.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-101**: App macOS gốc tên "EZVIZ Monitor", icon `assets/EZVIZ-Monitor.icns`, hiện trên Dock, mở được từ Finder/Applications, hỗ trợ điều khiển cửa sổ chuẩn, Cmd+Q, chế độ sáng/tối, theo Apple HIG.
- **FR-102**: App sở hữu tiến trình backend: Bắt đầu, Dừng, Khởi động lại; trạng thái Đang khởi động/Đang chạy/Đã dừng/Lỗi.
- **FR-103**: Đóng cửa sổ chỉ ẩn cửa sổ; bấm Dock mở lại; Cmd+Q/Quit dừng backend êm (≤ 10 giây, quá hạn thì buộc dừng) rồi thoát.
- **FR-104**: Không để sót tiến trình: backend tự thoát khi app mất (EOF stdin hoặc tiến trình cha đổi).
- **FR-105**: Không tự chạy lại giám sát sau khi người dùng Dừng hoặc thoát app.
- **FR-106**: Tuỳ chọn Mở khi đăng nhập (Login Item của app) và Bắt đầu giám sát khi mở app; mặc định tắt.
- **FR-107**: Không bao giờ có hai tiến trình giám sát cùng lúc (khoá tiến trình của 001); xung đột thì báo rõ.
- **FR-108**: Phát hiện LaunchAgent `com.local.ezviz-monitor` và app phụ cũ; chỉ chuyển đổi khi người dùng đồng ý; sao lưu plist; không sửa `.env`, `config.toml`, `data/`.
- **FR-109**: Dashboard và thẻ camera theo User Story 3.
- **FR-110**: Ảnh chụp định kỳ theo User Story 4, dùng `MediaStore` và `EventsLog` hiện có; chu kỳ theo từng camera (`[[cameras]].snapshot_seconds`), mặc định camera cửa = `schedule.door_snapshot_seconds`, camera khác = `schedule.snapshot_minutes` × 60.
- **FR-111**: Chụp ngay theo yêu cầu tạo ảnh và dòng `type: "scheduled"`, `source: "manual"`; được phép cả ngoài giờ mở cửa.
- **FR-112**: Bật/tắt theo dõi từng camera ghi vào `[[cameras]].enabled`.
- **FR-113**: Thư viện ảnh theo User Story 5.
- **FR-114**: Settings theo User Story 6; kiểm tra bằng backend; giữ chú thích `config.toml`; secret chỉ đi qua stdin, không qua tham số dòng lệnh, log hay giao diện.
- **FR-115**: Activity theo User Story 7 và nút Mở thư mục log.
- **FR-116**: Giao tiếp app ↔ backend bằng JSON theo dòng qua stdin/stdout của tiến trình con; khởi chạy bằng mảng tham số, không ghép chuỗi lệnh shell.
- **FR-117**: Gói `.app` kèm Python và thư viện để chạy độc lập; giữ nguyên các lệnh CLI để phát triển/gỡ lỗi; không ghi cứng đường dẫn riêng của người dùng.
- **FR-118**: Giữ định dạng `data/` cho ChatGPT (`README_for_ChatGPT.md`, `events.jsonl`, `snapshots/`, `clips/`).

### Key Entities

- **Workspace**: thư mục chứa `config.toml` và `.env` (thư mục dự án của 001); app nhớ đường dẫn trong UserDefaults.
- **BackendState**: ảnh chụp trạng thái backend gửi lên app (xem `contracts/ipc.md`).
- **ActivityEntry**: một dòng nhật ký: giờ, mức độ, nhóm, nội dung.

## Success Criteria *(mandatory)*

- **SC-101**: Người dùng làm được trọn 10 bước nghiệm thu (mở app → Dock → Start → camera online → thấy ảnh tự chụp → Stop → Start lại → Cmd+Q → không còn tiến trình → mở lại còn nguyên cài đặt) mà không mở Terminal.
- **SC-102**: Sau Dừng hoặc thoát, 0 tiến trình backend còn chạy trong ≤ 10 giây.
- **SC-103**: Giao diện không bị khựng quá 100 ms khi thư viện có 5.000 ảnh trong một ngày.
- **SC-104**: Trong giờ mở cửa, ≥ 95% lượt chụp định kỳ của camera online tạo được ảnh kèm dòng `scheduled`.
- **SC-105**: Không secret nào xuất hiện trong giao diện, log, `data/`, mã nguồn hay lịch sử git.

## Assumptions

- macOS 14 trở lên, Apple Silicon; build bằng Xcode/Swift có sẵn trên máy.
- App không sandbox, ký ad-hoc để dùng trên chính máy này; phân phối cho máy khác (notarize) ngoài phạm vi.
- ffmpeg (cho clip, feature 001 US7) không được đóng gói; dùng bản Homebrew nếu có.
- Telegram vẫn tuỳ chọn; thông báo macOS gửi từ backend như feature 001.
