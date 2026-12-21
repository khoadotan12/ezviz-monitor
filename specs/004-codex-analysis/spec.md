# Feature Specification: Phân tích hôm nay bằng Codex

> **Đã gỡ (2026-12-20, feature 005)**: tính năng này không còn trong app. Tài liệu giữ lại để tham khảo.

**Feature Branch**: `feat/004-codex-analysis`
**Created**: 2026-12-16
**Status**: Implemented
**Input**: Thêm nút "Phân tích hôm nay" vào app EZVIZ Monitor để gửi yêu cầu phân tích dữ liệu camera của ngày hiện tại vào một cuộc trò chuyện Codex có sẵn, bằng Codex CLI cài trên máy.

## Phạm vi

App chỉ **gửi yêu cầu** (lời nhắn tiếng Việt và đường dẫn thư mục dữ liệu) vào một thread Codex. Codex tự đọc dữ liệu và trả lời trong chính thread đó. App không tải ảnh hay video lên, không hiện báo cáo AI, không tự gửi theo lịch, và không đụng tới backend Python hay việc giám sát camera.

## User Scenarios & Testing

### User Story 1 - Gửi yêu cầu phân tích hôm nay (Priority: P1)

Người dùng bấm "Phân tích hôm nay" trên thanh công cụ. App kiểm tra Codex CLI, đăng nhập, thread và dữ liệu hôm nay, rồi xếp lời nhắn vào thread Codex đã cấu hình và báo kết quả.

**Acceptance Scenarios**:

1. **Given** Codex CLI có lệnh `queue`, đã đăng nhập, thread tồn tại và hôm nay có dữ liệu, **When** bấm nút, **Then** app chạy `codex queue --thread <id> --message <prompt> --resume`, hiện "Đã gửi yêu cầu phân tích đến Codex." và ghi một dòng vào màn Hoạt động.
2. **Given** lệnh trả mã 0 nhưng in `Warning: message was queued, but could not resume thread`, **When** bấm nút, **Then** app báo "đã xếp hàng nhưng chưa resume được" và gợi ý mở Codex để chạy thread, không báo là đã phân tích xong.
3. **Given** đang gửi, **When** bấm nút lần nữa, **Then** không có lần gửi thứ hai; nút hiện vòng quay và bị khoá.
4. **Given** giám sát đang chạy hoặc đang dừng, **When** bấm nút, **Then** việc gửi không ảnh hưởng tiến trình giám sát.

### User Story 2 - Cấu hình Codex trong Settings (Priority: P1)

Tab "Codex" trong Settings có: bật/tắt tích hợp, đường dẫn Codex CLI (tự tìm hoặc nhập tay), Thread ID, và nút Kiểm tra kết nối (không gửi tin nào).

**Acceptance Scenarios**:

1. **Given** chưa nhập đường dẫn, **When** mở tab, **Then** app hiện đường dẫn tự tìm được ở các vị trí cài phổ biến.
2. **Given** Thread ID sai, **When** bấm Kiểm tra kết nối, **Then** app báo không tìm thấy thread mà không gửi gì vào Codex.

### Edge Cases

- Không tìm thấy Codex CLI → "Không tìm thấy Codex CLI. Vui lòng kiểm tra cài đặt."
- CLI cũ không có `queue` → báo cần cập nhật Codex.
- `codex login status` in "Not logged in" (mã thoát vẫn là 0) → "Vui lòng đăng nhập Codex trước khi sử dụng."
- Thread ID trống, sai, hoặc thread đã lưu trữ → báo cụ thể.
- Thư mục dữ liệu không tồn tại → báo đường dẫn.
- Hôm nay chưa có ảnh, clip, video tải về hay dòng `events.jsonl` nào → "Chưa có dữ liệu camera hôm nay để phân tích."
- Lệnh lỗi hoặc treo quá thời gian chờ → "Không thể gửi yêu cầu đến Codex." kèm chi tiết đã làm sạch.

## Requirements

- **FR-401**: Nút "Phân tích hôm nay" trên thanh công cụ, biểu tượng `sparkles` màu tím, tooltip "Gửi yêu cầu phân tích dữ liệu hôm nay đến Codex", vòng quay khi đang gửi, chặn bấm trùng, dùng được khi giám sát đang dừng.
- **FR-402**: Gọi Codex CLI bằng `Foundation.Process`, mỗi đối số riêng biệt; không dùng shell, AppleScript hay tự động hoá giao diện.
- **FR-403**: Tìm CLI theo thứ tự: đường dẫn tự đặt trong Settings, `/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`, `/opt/homebrew/bin/codex`, `/usr/local/bin/codex`, `~/.local/bin/codex`, rồi `PATH`.
- **FR-404**: Lời nhắn sinh theo ngày hiện tại ở múi giờ Asia/Ho_Chi_Minh (`DD/MM/YYYY`) và thư mục dữ liệu thật đang cấu hình, đúng mẫu trong yêu cầu.
- **FR-405**: Trước khi gửi phải kiểm tra lần lượt: tích hợp đang bật, CLI tồn tại và chạy được, CLI có `queue`, đã đăng nhập, Thread ID hợp lệ và có trong Codex, thư mục dữ liệu tồn tại, hôm nay có dữ liệu.
- **FR-406**: Đọc cả stdout lẫn stderr kể cả khi mã thoát là 0, và phân biệt 3 kết quả: đã xếp hàng; đã xếp hàng nhưng không resume được; không xếp hàng được.
- **FR-407**: Không bao giờ báo rằng phân tích đã xong; chỉ báo trạng thái gửi.
- **FR-408**: Settings → Codex: bật/tắt, đường dẫn CLI (tự tìm), Thread ID, nút Kiểm tra kết nối không gửi tin. Lưu trong UserDefaults của máy; không có Thread ID mặc định trong code hay Git.
- **FR-409**: Lời nhắn chỉ chứa hướng dẫn phân tích và đường dẫn thư mục dữ liệu; không chứa secret EZVIZ, Telegram, token hay nội dung `.env`. Không cần OpenAI API key; dùng đăng nhập Codex sẵn có.
- **FR-410**: Mỗi lần gửi ghi vào màn Hoạt động: giờ gửi, ngày được phân tích, trạng thái, lỗi đã làm sạch (bỏ mã màu, rút gọn, che token).
- **FR-411**: Chỉ gửi khi người dùng bấm nút; không tự gửi theo lịch.

## Success Criteria

- **SC-401**: Bấm nút → trong vòng 15 giây có thông báo trạng thái rõ ràng (thành công, cảnh báo hoặc lỗi), giám sát không bị gián đoạn.
- **SC-402**: Test tự động bao phủ: sinh lời nhắn, ngày và múi giờ, đường dẫn có dấu cách và tiếng Việt, tìm CLI, thiếu cấu hình, gửi thành công, gửi lỗi, cảnh báo resume, chặn bấm trùng; tất cả chạy với CLI giả, không gửi tin thật.

## Assumptions

- Codex CLI 0.178 có `codex queue --thread --message --resume`. Khi resume thất bại, CLI in cảnh báo và vẫn thoát với mã 0.
- `codex login status` thoát với mã 0 cả khi chưa đăng nhập; phải đọc nội dung ("Logged in" / "Not logged in").
- Thread của Codex lưu ở `$CODEX_HOME` (mặc định `~/.codex`): `sessions/**/rollout-*-<id>.jsonl`, `archived_sessions/`, và `session_index.jsonl`.
