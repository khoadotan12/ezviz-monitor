# Feature Specification: Tự tải video thẻ nhớ nền, giờ mở cửa 06–13, dọn media theo ngày N-4

**Feature Branch**: `feat/005-background-playback`
**Created**: 2026-12-20
**Status**: Implemented (chờ kiểm chứng với camera thật)
**Input**: `Claude-Code-EZVIZ-background-playback.md` (yêu cầu của người dùng, 6 mục)

## User Scenarios & Testing

### User Story 1 — Video giờ mở cửa tự về máy (P1)

Chủ quán muốn có video thẻ nhớ của C6N và H3C trong giờ mở cửa mà không phải bấm tải từng khoảng.

**Acceptance Scenarios**:

1. **Given** đang giám sát lúc 09:12, **When** app khởi động, **Then** tải các khung 06:00–09:00 của cả hai camera và gửi đúng một tin tổng hợp; khung 09:00–09:30 được tải sau 09:30:08.
2. **Given** khung 08:00–08:30 của H3C thiếu 08:15–08:20 sau 3 lần thử, **Then** tin là "Video 08:00–08:30 còn thiếu · C6N đủ · H3C thiếu 08:15–08:20" và khoảng đó không bị tải lại ở mỗi tick.
3. **Given** đang tải, **When** bấm Dừng hoặc Thoát, **Then** không còn tiến trình sót, không có tin "huỷ", lần sau tải tiếp phần còn lại.

### User Story 2 — Lịch chụp H3C 5 phút và Chụp ngay dời lịch (P1)

1. H3C chụp tay thành công lúc 09:03:20 → lượt tự động kế tiếp 09:08:20; C6N không bị ảnh hưởng.
2. Chụp lỗi → lịch giữ nguyên. Chụp lúc 12:58 → lượt tới 06:00 hôm sau.

### User Story 3 — Bớt thông báo, đủ dữ liệu (P1)

1. Phát hiện người/chuyển động: vẫn lưu vào `events.jsonl` (kể cả `abnormal`), không gửi macOS/Telegram; không còn tin tổng kết số người.
2. Camera offline, thẻ nhớ, lỗi đăng nhập, ổ đĩa: giữ nguyên.

### User Story 4 — Dọn ảnh và video theo ngày (P2)

1. Ảnh `snapshots/` và video `playback/` của đúng ngày N-4 (theo ngày trong tên file) bị xoá, mỗi ngày một lần; các ngày khác giữ nguyên (22/12 chỉ xoá 18/12); file đang tải, file tạm, file tên lạ, symlink, thư mục khác không bị đụng.
2. `events.jsonl` và clip vẫn giữ 30 ngày; dòng trỏ tới ảnh đã dọn không làm `validate-data` báo lỗi.

### User Story 5 — Gỡ nút "Phân tích hôm nay" (P2)

Theo yêu cầu ngày 2026-12-20, tính năng gửi yêu cầu phân tích vào Codex (feature 004) được gỡ hẳn khỏi app: nút trên thanh công cụ, tab Settings → Codex, dịch vụ gọi Codex CLI và test. Phân tích dữ liệu làm bên ngoài app.

### Edge Cases

- Mở app sau 13:30: tải bù cả 15 khung trong một lượt, một tin.
- Khung đã có đủ file (tải tay trước đó): đánh dấu xong, không gửi tin.
- Hàng đợi cũ hơn hạn giữ media: đánh dấu hết hạn, không tải.
- Tin phát hiện người cũ còn trong hàng đợi Telegram: bỏ khi khởi động.

## Requirements

- **FR-501** Giờ mở cửa mặc định 06:00–13:30 (Asia/Ho_Chi_Minh); workspace có sẵn với `open_end = "12:00"` được đổi một lần, sửa đổi sau đó của người dùng được giữ.
- **FR-502** H3C mặc định `snapshot_seconds = 300`; C6N giữ 60 giây.
- **FR-503** Chụp ngay thành công đặt lượt kế tiếp = giờ chụp + chu kỳ (gập về giờ mở cửa); thất bại không đổi lịch; camera đang tắt không chụp được.
- **FR-504** 15 khung 30 phút mỗi camera (06:00–06:30 … 13:00–13:30); tải sau giờ kết thúc + 8 giây; không xin video sau giờ đóng cửa hay video tương lai.
- **FR-505** Tải bù khi khởi động, thức dậy, có mạng lại; tiến độ lưu theo camera/ngày/khung; không chạy trùng; khoảng thiếu đã hết lượt không thử lại.
- **FR-506** Dùng lại pipeline `playback.py`: MP4 5 phút, tối đa 8 luồng cho cả tải tay và tự tải, 4×→2×→1×, thử lại 3 lần, giữ `_partial`.
- **FR-507** Một bộ điều phối với số worker giới hạn; không chặn scheduler, IPC, ảnh định kỳ hay main actor.
- **FR-508** Một thông báo cho mỗi lượt sau khi mọi camera xong; phân biệt đủ/thiếu/lỗi; không tin rỗng, trùng, huỷ.
- **FR-509** Không gửi thông báo phát hiện người và tổng kết số người; vẫn lưu dữ liệu.
- **FR-510** Mỗi ngày một lần xoá media của đúng ngày N-4 (`media_retention_days`, mặc định 4), chỉ trong `snapshots/` và `playback/`; có dry run. *(Từ 007: phải được người dùng đồng ý, xem specs/007-cleanup-confirm/. Từ 008: gồm cả mọi ngày cũ hơn N-4.)*
- **FR-511** Dashboard: lượt tới, khung đang tải, tiến độ, khoảng thiếu, kết quả gần nhất; màn Video thẻ nhớ làm mới khi có file mới.
- **FR-512** Gỡ tính năng Phân tích hôm nay qua Codex (nút, Settings → Codex, dịch vụ CLI).
- **FR-513** App mở là tự giám sát, bất kể giờ mở cửa; không có nút Bắt đầu giám sát. Backend lỗi hoặc thoát bất thường thì app báo lỗi và tự thử lại sau 1, 5, 15 phút (chạy ổn 10 phút thì tính lại từ đầu); Mac thức dậy, đổi cài đặt hoặc đổi thư mục thì thử lại ngay. Bỏ nút Dừng, Khởi động lại, tuỳ chọn "Bắt đầu giám sát khi mở app" và công tắc Theo dõi trên thẻ camera; giám sát dừng khi thoát app. Giao diện chỉ hiện "Đang mở cửa" hoặc "Ngoài giờ", không hiện nhãn "Đang chạy" hay thời gian đã chạy; chỉ báo trạng thái giám sát khi chưa chạy hoặc lỗi. Tổng quan có 4 ô: ảnh hôm nay / tổng, video thẻ nhớ hôm nay / tổng, số ảnh và video sẽ xoá ngày mai, dung lượng dữ liệu; đếm theo file trong `snapshots/` và `playback/`.
- **FR-514** Mac mất mạng hoặc ngủ giữa lúc tự tải không tính vào số lần thử/hoãn: khung giữ phần đã lưu, về hàng đợi, hỏi lại mỗi phút và tải tiếp khi có mạng, trong hạn giữ video. Lỗi do camera hoặc máy chủ vẫn tính như FR-505/FR-506.

## Success Criteria

- **SC-501** Test giả lập: 15 khung đủ, khởi động muộn, thức dậy, khởi động lại, khung cuối, tick trùng, thiếu một phần, hết lượt thử, dọn ngày N-4, symlink, dời lịch chụp, chặn thông báo, đúng một tin mỗi lượt, migration.
- **SC-502** Smoke test bản `.app`: ảnh cửa sổ có nội dung, đóng/mở lại cửa sổ được; main thread không đứng quá 250 ms; Quit không để lại tiến trình.
